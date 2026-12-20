import glob
import json
import logging
import os
import subprocess
import threading
import time

import pwnagotchi.plugins as plugins
import pwnagotchi.ui.fonts as fonts
import pwnagotchi.ui.view as view
from pwnagotchi.ui.components import Widget


def _safe_val(ui, key, default=''):
    try:
        val = ui._state.get(key)
        return default if val is None else str(val)
    except Exception:
        return default


class Hunt3rOverlay(Widget):
    """Full-canvas overlay: rotating info page and handshake splash."""

    def __init__(self, plugin):
        super().__init__((0, 0), color=0)
        self._plugin = plugin

    def draw(self, canvas, drawer):
        mode = self._plugin.mode
        if mode == 'main':
            return

        w, h = canvas.size
        bg = view.WHITE
        fg = view.BLACK
        drawer.rectangle([0, 0, w, h], fill=bg)

        if mode == 'info':
            drawer.text((4, 1), 'Hunt3rSh3ll // STATUS', font=fonts.Bold, fill=fg)
            drawer.line([0, 13, w, 13], fill=fg, width=1)
            y = 15
            for label, value in self._plugin.info_lines:
                drawer.text((4, y), label, font=fonts.Bold, fill=fg)
                drawer.text((48, y), str(value)[:33], font=fonts.Medium, fill=fg)
                y += 11
            return

        if mode == 'pwnd':
            drawer.rectangle([3, 3, w - 4, h - 4], outline=fg, width=2)
            drawer.text((w // 2, 10), 'PWND!', font=fonts.BoldBig, anchor='ma', fill=fg)
            drawer.text((w // 2, 42), (self._plugin.pwnd_ssid or 'handshake')[:26],
                        font=fonts.Bold, anchor='ma', fill=fg)
            drawer.text((w // 2, 60), 'handshake capturado', font=fonts.Medium,
                        anchor='ma', fill=fg)
            drawer.text((w // 2, 78), '> shell aberto em breve', font=fonts.Medium,
                        anchor='ma', fill=fg)
            drawer.text((w // 2, 99), '[+] Hunt3rSh3ll', font=fonts.BoldSmall,
                        anchor='ma', fill=fg)


class Hunt3rUi(plugins.Plugin):
    __author__ = 'm0ng3sh3ll'
    __version__ = '1.0.0'
    __license__ = 'GPL3'
    __description__ = 'Hunt3rSh3ll rotating status page and handshake splash screen'

    def __init__(self):
        self._ui = None
        self._overlay = None
        self._thread = None
        self._stop = threading.Event()
        self._wake = threading.Event()
        self.mode = 'main'
        self.info_lines = []
        self.pwnd_ssid = ''
        self.pwnd_until = 0.0
        self.cycle_seconds = 20.0
        self.info_seconds = 8.0
        self.pwnd_seconds = 5.0
        self._next_info = 0.0
        self._next_main = 0.0

    def on_loaded(self):
        try:
            self.cycle_seconds = float(self.options.get('cycle_seconds', 20))
        except Exception:
            self.cycle_seconds = 20.0
        try:
            self.info_seconds = float(self.options.get('info_seconds', 8))
        except Exception:
            self.info_seconds = 8.0
        try:
            self.pwnd_seconds = float(self.options.get('pwnd_seconds', 5))
        except Exception:
            self.pwnd_seconds = 5.0
        logging.info('[hunt3r_ui] loaded (cycle=%ss info=%ss pwnd=%ss)',
                     self.cycle_seconds, self.info_seconds, self.pwnd_seconds)

    def on_ui_setup(self, ui):
        self._ui = ui
        self._overlay = Hunt3rOverlay(self)
        try:
            ui.add_element('hunt3r_overlay', self._overlay)
        except Exception:
            logging.exception('[hunt3r_ui] could not add overlay element')
        self._next_info = time.time() + self.cycle_seconds
        self._stop.clear()
        if self._thread is None or not self._thread.is_alive():
            self._thread = threading.Thread(target=self._loop, daemon=True)
            self._thread.start()

    def on_unload(self, ui):
        self._stop.set()
        self._wake.set()
        try:
            ui.remove_element('hunt3r_overlay')
        except Exception:
            pass

    def on_handshake(self, agent, filename, ap, sta):
        ssid = ''
        try:
            if isinstance(ap, dict):
                name = ap.get('hostname') or ''
                ssid = name if name and name != '<hidden>' else (ap.get('mac') or '')
            else:
                ssid = str(ap or '')
            if not ssid or ssid == '<hidden>':
                try:
                    ssid = agent.view()._state.get('last_pwnd_name') or ssid
                except Exception:
                    pass
        except Exception:
            ssid = ''
        self.pwnd_ssid = (ssid or 'handshake')[:26]
        self.pwnd_until = time.time() + self.pwnd_seconds
        self.mode = 'pwnd'
        self._force_update()
        self._wake.set()
        logging.info('[hunt3r_ui] splash PWND! for %s', self.pwnd_ssid)

    def _force_update(self):
        ui = self._ui
        if ui is None:
            return
        try:
            ui.update(force=True)
        except Exception as e:
            logging.debug('[hunt3r_ui] force update failed: %s', e)

    def _move_overlay_to_top(self):
        ui = self._ui
        if ui is None or self._overlay is None:
            return
        try:
            with ui._lock:
                state = ui._state
                with state._lock:
                    state._state.pop('hunt3r_overlay', None)
                    state._state['hunt3r_overlay'] = self._overlay
                    state._changes['hunt3r_overlay'] = True
        except Exception as e:
            logging.debug('[hunt3r_ui] could not reorder overlay: %s', e)

    def _loop(self):
        # Let the other plugins finish their ui_setup callbacks, then make
        # sure our overlay is drawn last (on top of every other element).
        time.sleep(1.5)
        self._move_overlay_to_top()
        while not self._stop.is_set():
            now = time.time()
            try:
                if self.mode == 'pwnd':
                    if now >= self.pwnd_until:
                        self.mode = 'main'
                        self._next_info = now + self.cycle_seconds
                        self._force_update()
                elif self.mode == 'info':
                    if now >= self._next_main:
                        self.mode = 'main'
                        self._next_info = now + self.cycle_seconds
                        self._force_update()
                elif self.mode == 'main' and now >= self._next_info:
                    self.info_lines = self._collect_info()
                    self.mode = 'info'
                    self._next_main = now + self.info_seconds
                    self._force_update()
            except Exception:
                logging.exception('[hunt3r_ui] loop error')
            self._wake.wait(0.5)
            self._wake.clear()

    def _collect_info(self):
        ui = self._ui
        lines = []
        # IP address (prefer USB gadget, then ethernet, bluetooth, wifi)
        ip_text = 'sem rede'
        try:
            out = subprocess.check_output(['ip', '-4', '-o', 'addr'], text=True, timeout=2)
            addrs = {}
            for line in out.splitlines():
                parts = line.split()
                if len(parts) >= 4:
                    addrs[parts[1]] = parts[3].split('/')[0]
            for name in ('usb0', 'eth0', 'bnep0', 'wlan0'):
                if name in addrs:
                    ip_text = '%s %s' % (name, addrs[name])
                    break
            else:
                for name, addr in addrs.items():
                    if name != 'lo':
                        ip_text = '%s %s' % (name, addr)
                        break
        except Exception:
            pass
        lines.append(('IP', ip_text))

        # Active WiFi interface and driver (internal brcmfmac or external USB)
        src_iface = 'wlan0'
        try:
            with open('/run/pwnagotchi-mon0-src-iface') as f:
                saved = f.read().strip()
                if saved:
                    src_iface = saved
        except Exception:
            pass
        driver = '?'
        for path in ('/sys/class/net/mon0/device/driver',
                     '/sys/class/net/%s/device/driver' % src_iface,
                     '/sys/class/net/wlan0/device/driver'):
            try:
                if os.path.exists(path):
                    candidate = os.path.basename(os.path.realpath(path))
                    if candidate and candidate not in ('?', '.'):
                        driver = candidate
                        break
            except Exception:
                continue
        kind = 'INT' if (src_iface == 'wlan0' and driver == 'brcmfmac') else 'EXT'
        lines.append(('WIFI', '%s %s (%s)' % (kind, src_iface, driver)))

        # Bluetooth adapter state and Bluetooth PAN tether address.
        bt_on = False
        bt_ip = ''
        try:
            out = subprocess.check_output(['bluetoothctl', 'show'], text=True, timeout=2)
            for raw in out.splitlines():
                s = raw.strip()
                if s.lower().startswith('powered:'):
                    bt_on = s.split(':', 1)[1].strip().lower() == 'yes'
        except Exception:
            # Fallback: rfkill state of the first hci controller.
            for state_path in glob.glob('/sys/class/bluetooth/hci*/rfkill*/state'):
                try:
                    with open(state_path) as fp:
                        bt_on = fp.read().strip() == '1'
                    break
                except Exception:
                    pass
        try:
            out = subprocess.check_output(['ip', '-4', '-o', 'addr', 'show', 'bnep0'],
                                          text=True, timeout=2)
            for line in out.splitlines():
                parts = line.split()
                if len(parts) >= 4:
                    bt_ip = parts[3].split('/')[0]
                    break
        except Exception:
            pass
        if bt_on:
            bt_text = 'ON' if not bt_ip else 'ON tether %s' % bt_ip
        else:
            bt_text = 'OFF'
        lines.append(('BT', bt_text))

        # Battery from the UPS Lite element (updated by ups_lite plugin)
        bat_val = _safe_val(ui, 'ups_val')
        bat_lbl = _safe_val(ui, 'ups_lbl')
        lines.append(('BAT', ('%s %s' % (bat_val, bat_lbl)).strip() if bat_val else '--'))

        # Temperature
        temp_text = '-'
        try:
            with open('/sys/class/thermal/thermal_zone0/temp') as f:
                temp_text = '%.0fC' % (int(f.read().strip()) / 1000.0)
        except Exception:
            pass

        # CPU load + RAM usage
        load1 = '-'
        try:
            with open('/proc/loadavg') as f:
                load1 = f.read().split()[0]
        except Exception:
            pass
        ram_text = '-'
        try:
            mem = {}
            with open('/proc/meminfo') as f:
                for line in f:
                    k, v = line.split(':', 1)
                    if k in ('MemTotal', 'MemAvailable'):
                        mem[k] = int(v.strip().split()[0])
            used = 100.0 * (mem['MemTotal'] - mem['MemAvailable']) / mem['MemTotal']
            ram_text = '%d%%' % round(used)
        except Exception:
            pass
        lines.append(('TEMP', temp_text))
        lines.append(('CPU', 'load %s  RAM %s' % (load1, ram_text)))

        # AI age / brain availability / current mode
        age = '0'
        try:
            with open('/root/brain.json') as f:
                age = str(json.load(f).get('epochs_trained', 0))
        except Exception:
            pass
        brain = 'ON' if os.path.isfile('/root/brain.nn') else 'WAIT'
        mode = _safe_val(ui, 'mode', 'AUTO').strip() or 'AUTO'
        lines.append(('AI', '%s  AGE %s' % (brain, age)))

        # Network counters
        ch = _safe_val(ui, 'channel', '--')
        aps = _safe_val(ui, 'aps', '-')
        pwnd = _safe_val(ui, 'shakes', '-')
        lines.append(('NET', 'CH %s  APS %s' % (ch, aps)))
        lines.append(('PWND', '%s  %s' % (pwnd, mode)))
        return lines
