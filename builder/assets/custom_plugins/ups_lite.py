import logging
import struct
import threading
import time

import pwnagotchi
import pwnagotchi.plugins as plugins
import pwnagotchi.ui.fonts as fonts
from pwnagotchi.ui.components import Text
import pwnagotchi.ui.view as view

# UPS Lite v1.1 / v1.2 live at I2C address 0x36; v1.3 lives at 0x62.
# Registers: 0x02 voltage, 0x04 capacity. Charge status is GPIO4 on v1.1/1.2
# when the board jumper is bridged.

DEFAULT_SHUTDOWN_PCT = 8
DEFAULT_SMOOTHING_SECONDS = 20
DEFAULT_MONITOR_INTERVAL = 15
DEFAULT_LOW_READINGS = 3


class UpsLite(plugins.Plugin):
    __author__ = 'evilsocket@gmail.com, m0ng3sh3ll'
    __version__ = '2.0.0'
    __license__ = 'GPL3'
    __description__ = 'UPS Lite v1.x battery monitor with smoothing and safe low-battery shutdown'

    def __init__(self):
        self._bus = None
        self._address = 0x36
        self._gpio = None
        self._lock = threading.Lock()
        self._history = []
        self._capacity = None
        self._voltage = None
        self._charging = False
        self._low_count = 0
        self._shutdown_triggered = False
        self._announced = False
        self._stop = threading.Event()
        self._thread = None

    def on_loaded(self):
        try:
            import smbus
            self._bus = smbus.SMBus(1)
        except Exception as e:
            logging.error("[ups_lite] could not open I2C bus: %s", e)
            self._bus = None
            return

        configured = int(self.options.get('address', 0) or 0)
        self._candidates = [configured] if configured else [0x36, 0x62]
        self._address = self._find_gauge(self._candidates)

        try:
            import RPi.GPIO as GPIO
            GPIO.setwarnings(False)
            GPIO.setmode(GPIO.BCM)
            GPIO.setup(4, GPIO.IN)
            self._gpio = GPIO
        except Exception as e:
            logging.warning("[ups_lite] GPIO4 charge detection unavailable: %s", e)
            self._gpio = None

        if self._address is None:
            logging.warning("[ups_lite] fuel gauge not found at 0x36/0x62; battery % will show -- (check battery connector and I2C pins)")
        else:
            logging.info("[ups_lite] using I2C address 0x%02x", self._address)

        # Take one sample before the UI asks for it, so the first frame is real.
        self._sample()

        self._stop.clear()
        self._thread = threading.Thread(target=self._monitor, daemon=True)
        self._thread.start()

    def on_ui_setup(self, ui):
        edge = ui._layout.get('battery_right_edge', ui.width() - 1)
        ui.add_element(
            "ups_lbl",
            Text(
                color=view.BLACK,
                value="BAT",
                position=(0, 0),
                right_edge=edge,
                font=fonts.Bold,
            ),
        )
        ui.add_element(
            "ups_val",
            Text(
                color=view.BLACK,
                value="0%",
                position=(0, 0),
                right_edge=edge,
                font=fonts.Medium,
            ),
        )

    def _init_gauge(self, addr):
        """Run the vendor quick-start sequence before reading a gauge."""
        if addr == 0x36:
            # MAX17040G (UPS Lite V1.2): PowerOnReset + QuickStart
            try:
                self._bus.write_word_data(0x36, 0xFE, 0x0054)
            except Exception:
                pass
            self._bus.write_word_data(0x36, 0x06, 0x4000)
        elif addr == 0x62:
            # CW2015 (UPS Lite V1.3): QuickStart wakes the fuel gauge;
            # before this write it ACKs but returns zeros.
            self._bus.write_word_data(0x62, 0x0A, 0x30)

    def _find_gauge(self, candidates):
        for addr in candidates:
            try:
                self._init_gauge(addr)
                v_raw = self._bus.read_word_data(addr, 2)
                c_raw = self._bus.read_word_data(addr, 4)
                voltage, capacity = self._decode(addr, v_raw, c_raw)
                if 1.0 <= voltage <= 6.0 and 0.0 <= capacity <= 110.0:
                    return addr
            except Exception:
                continue
        return None

    @staticmethod
    def _decode(addr, v_raw, c_raw):
        v_swapped = struct.unpack("<H", struct.pack(">H", v_raw))[0]
        c_swapped = struct.unpack("<H", struct.pack(">H", c_raw))[0]
        if addr == 0x62:
            # CW2015: LSB = 305 uV
            voltage = v_swapped * 0.305 / 1000.0
        else:
            # MAX17040G: LSB = 1.25mV / 16
            voltage = v_swapped * 1.25 / 1000.0 / 16.0
        capacity = c_swapped / 256.0
        return voltage, capacity

    def _read_raw(self):
        with self._lock:
            if self._bus is None:
                return None
            if self._address is None:
                # Retry detection in case the UPS battery was just connected.
                self._address = self._find_gauge(self._candidates)
                if self._address is None:
                    return None
                logging.info("[ups_lite] fuel gauge detected at 0x%02x", self._address)
            v_raw = self._bus.read_word_data(self._address, 2)
            c_raw = self._bus.read_word_data(self._address, 4)
        return self._decode(self._address, v_raw, c_raw)

    def _read_charging(self):
        if self._gpio is None:
            return False
        try:
            return self._gpio.input(4) == self._gpio.HIGH
        except Exception:
            return False

    def _sample(self):
        try:
            raw = self._read_raw()
        except Exception as e:
            logging.debug("[ups_lite] I2C read error: %s", e)
            return None
        if raw is None:
            return None

        voltage, capacity = raw
        # Reject obviously bogus values before they poison the average.
        if not (0.0 <= capacity <= 110.0) or not (1.0 <= voltage <= 6.0):
            # Try re-initializing once: CW2015 can fall asleep and answer 0.
            try:
                self._init_gauge(self._address)
                voltage, capacity = self._read_raw()
            except Exception:
                pass
            if not (0.0 <= capacity <= 110.0) or not (1.0 <= voltage <= 6.0):
                logging.debug("[ups_lite] ignoring implausible reading: %.2fV %.1f%%", voltage, capacity)
                return None
        capacity = max(0.0, min(100.0, capacity))

        charging = self._read_charging()
        now = time.time()
        window = max(1.0, float(self.options.get('smoothing_seconds', DEFAULT_SMOOTHING_SECONDS)))

        self._history.append((now, capacity, voltage))
        self._history = [r for r in self._history if now - r[0] <= window]
        if not self._history:
            self._history = [(now, capacity, voltage)]

        self._capacity = int(round(sum(r[1] for r in self._history) / len(self._history)))
        self._voltage = sum(r[2] for r in self._history) / len(self._history)
        if not self._announced:
            self._announced = True
            logging.info("[ups_lite] battery %d%% %.2fV %s", self._capacity, self._voltage,
                         "CHG" if charging else "BAT")
        self._charging = charging
        return self._capacity

    def _maybe_shutdown(self, capacity):
        shutdown_pct = float(self.options.get('shutdown', DEFAULT_SHUTDOWN_PCT))
        low_needed = max(1, int(self.options.get('low_readings', DEFAULT_LOW_READINGS)))

        if capacity <= shutdown_pct and not self._charging:
            self._low_count += 1
        else:
            self._low_count = 0

        if self._low_count >= low_needed and not self._shutdown_triggered:
            self._shutdown_triggered = True
            logging.warning(
                "[ups_lite] battery at %d%% (<= %.1f%%) for %d checks while not charging: shutting down",
                capacity, shutdown_pct, self._low_count)
            try:
                pwnagotchi.shutdown()
            except Exception:
                logging.exception("[ups_lite] shutdown failed")
            return True
        return False

    def _monitor(self):
        interval = max(5, int(self.options.get('monitor_interval', DEFAULT_MONITOR_INTERVAL)))
        while not self._stop.wait(interval):
            capacity = self._sample()
            if capacity is None:
                continue
            if self._maybe_shutdown(capacity):
                return

    def on_ui_update(self, ui):
        if 'ups_lbl' not in ui._state._state:
            return
        if self._capacity is None:
            self._sample()
        label = "CHG" if self._charging else "BAT"
        val_text = f"{self._capacity}%" if self._capacity is not None else "--%"

        ui.set('ups_lbl', label)
        ui.set('ups_val', val_text)

        edge = ui._layout.get('battery_right_edge', ui.width() - 1)
        ups_val = ui._state._state.get('ups_val')
        ups_lbl = ui._state._state.get('ups_lbl')
        if ups_val is not None and ups_lbl is not None:
            ups_val.right_edge = edge
            val_width = ups_val.font.getlength(val_text)
            ups_lbl.right_edge = edge - val_width - 4

    def on_unload(self, ui):
        self._stop.set()
        if self._thread is not None:
            self._thread.join(timeout=2)
        if self._gpio is not None:
            try:
                self._gpio.cleanup(4)
            except Exception:
                pass
        with ui._lock:
            for element in ("ups_lbl", "ups_val"):
                try:
                    ui.remove_element(element)
                except Exception:
                    pass
