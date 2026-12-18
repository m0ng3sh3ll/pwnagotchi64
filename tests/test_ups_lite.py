"""Offline tests for the custom UPS Lite plugin (no I2C/GPIO hardware needed)."""
import importlib.util
import os
import sys
import types
import unittest

PLUGIN_PATH = os.path.join(
    os.path.dirname(__file__), '..', 'builder', 'assets', 'custom_plugins', 'ups_lite.py'
)


class _FakeBus:
    def __init__(self, voltage=3.9, capacity=55.0):
        self.voltage = voltage
        self.capacity = capacity
        self.reads = 0
        self.fail = False

    def _word(self, value):
        return value

    def read_word_data(self, addr, reg):
        if self.fail:
            raise OSError("i2c read failed")
        if addr == 0x62:
            raise OSError("no v1.3 board")
        self.reads += 1
        if reg == 2:
            raw = int(round(self.voltage * 1000 * 16 / 1.25))
            return ((raw & 0xFF) << 8) | (raw >> 8)
        if reg == 4:
            raw = int(round(self.capacity * 256))
            return ((raw & 0xFF) << 8) | (raw >> 8)
        raise OSError("bad register")

    def write_word_data(self, addr, reg, value):
        pass


class _FakeGPIO:
    BCM = "BCM"
    IN = "IN"
    HIGH = 1
    LOW = 0
    level = 1

    @classmethod
    def input(cls, pin):
        return cls.level

    @classmethod
    def setwarnings(cls, flag):
        pass

    @classmethod
    def setmode(cls, mode):
        pass

    @classmethod
    def setup(cls, pin, mode):
        pass

    @classmethod
    def cleanup(cls, pin=None):
        pass


class _FakeUI:
    def __init__(self):
        self._lock = __import__('threading').RLock()
        self._layout = {'width': 250, 'height': 122, 'battery_right_edge': 175}
        self._state = types.SimpleNamespace(_state={}, set_calls=[])

        def add_element(name, elem):
            self._state._state[name] = elem

        def remove_element(name):
            self._state._state.pop(name, None)

        self.add_element = add_element
        self.remove_element = remove_element

    def width(self):
        return 250

    def set(self, key, value):
        self._state.set_calls.append((key, value))
        if key in self._state._state:
            self._state._state[key].value = value


class _FakeText:
    def __init__(self, **kwargs):
        self.__dict__.update(kwargs)
        self.value = kwargs.get('value')
        self.font = types.SimpleNamespace(getlength=lambda s: len(s) * 6)
        self.right_edge = kwargs.get('right_edge')


class _FakePlugin:
    pass


def _load_plugin(fake_bus, shutdown_calls):
    smbus = types.ModuleType('smbus')
    smbus.SMBus = lambda bus: fake_bus
    sys.modules['smbus'] = smbus

    gpio = types.ModuleType('RPi.GPIO')
    for attr in ('BCM', 'IN', 'HIGH', 'LOW', 'input', 'setwarnings', 'setmode', 'setup', 'cleanup'):
        setattr(gpio, attr, getattr(_FakeGPIO, attr))
    rpi = types.ModuleType('RPi')
    rpi.GPIO = gpio
    sys.modules['RPi'] = rpi
    sys.modules['RPi.GPIO'] = gpio

    plugins_mod = types.ModuleType('pwnagotchi.plugins')
    plugins_mod.Plugin = _FakePlugin
    pwn_pkg = types.ModuleType('pwnagotchi')
    pwn_pkg.plugins = plugins_mod
    pwn_pkg.shutdown = lambda: shutdown_calls.append('shutdown')
    sys.modules['pwnagotchi'] = pwn_pkg
    sys.modules['pwnagotchi.plugins'] = plugins_mod

    fonts = types.ModuleType('pwnagotchi.ui.fonts')
    fonts.Bold = 'bold'
    fonts.Medium = 'medium'
    ui_pkg = types.ModuleType('pwnagotchi.ui')
    components = types.ModuleType('pwnagotchi.ui.components')
    components.Text = _FakeText
    view_mod = types.ModuleType('pwnagotchi.ui.view')
    view_mod.BLACK = 0
    ui_pkg.fonts = fonts
    ui_pkg.components = components
    ui_pkg.view = view_mod
    pwn_pkg.ui = ui_pkg
    sys.modules['pwnagotchi.ui'] = ui_pkg
    sys.modules['pwnagotchi.ui.fonts'] = fonts
    sys.modules['pwnagotchi.ui.components'] = components
    sys.modules['pwnagotchi.ui.view'] = view_mod

    spec = importlib.util.spec_from_file_location('ups_lite', PLUGIN_PATH)
    module = importlib.util.module_from_spec(spec)
    sys.modules['ups_lite'] = module
    spec.loader.exec_module(module)
    return module.UpsLite


class UpsLiteTests(unittest.TestCase):
    def setUp(self):
        self.shutdown_calls = []
        self.bus = _FakeBus()

    def test_reads_v12_address_and_voltage(self):
        cls = _load_plugin(self.bus, self.shutdown_calls)
        p = cls()
        p.options = {'shutdown': 8, 'smoothing_seconds': 20, 'monitor_interval': 60, 'low_readings': 2}
        p.on_loaded()
        self.assertEqual(p._address, 0x36)
        self.assertIsNotNone(p._capacity)
        self.assertAlmostEqual(p._capacity, 55, delta=1)
        self.assertAlmostEqual(p._voltage, 3.9, delta=0.05)
        self.assertTrue(p._charging)
        p._stop.set()
        p._thread.join(timeout=2)

    def test_ui_shows_battery_percentage(self):
        cls = _load_plugin(self.bus, self.shutdown_calls)
        p = cls()
        p.options = {'shutdown': 8, 'smoothing_seconds': 20, 'monitor_interval': 60, 'low_readings': 2}
        p.on_loaded()
        ui = _FakeUI()
        p.on_ui_setup(ui)
        p.on_ui_update(ui)
        self.assertEqual(ui._state._state['ups_lbl'].value, 'CHG')
        self.assertEqual(ui._state._state['ups_val'].value, '55%')
        p.on_unload(ui)
        self.assertNotIn('ups_val', ui._state._state)

    def test_low_battery_shutdown_requires_debounce_and_no_charge(self):
        _FakeGPIO.level = 0  # not charging
        self.bus.capacity = 5.0
        cls = _load_plugin(self.bus, self.shutdown_calls)
        p = cls()
        p.options = {'shutdown': 8, 'smoothing_seconds': 1, 'monitor_interval': 5, 'low_readings': 2}
        p.on_loaded()
        p._stop.set()
        p._thread.join(timeout=2)
        # One low reading is not enough (debounce).
        self.assertFalse(p._maybe_shutdown(5))
        self.assertEqual(self.shutdown_calls, [])
        # Second consecutive low reading triggers shutdown once.
        self.assertTrue(p._maybe_shutdown(5))
        self.assertFalse(p._maybe_shutdown(5))
        self.assertEqual(self.shutdown_calls, ['shutdown'])
        _FakeGPIO.level = 1

    def test_charging_blocks_low_battery_shutdown(self):
        _FakeGPIO.level = 1  # charging
        self.bus.capacity = 3.0
        cls = _load_plugin(self.bus, self.shutdown_calls)
        p = cls()
        p.options = {'shutdown': 8, 'smoothing_seconds': 1, 'monitor_interval': 5, 'low_readings': 1}
        p.on_loaded()
        p._stop.set()
        p._thread.join(timeout=2)
        for _ in range(3):
            p._history = []
            cap = p._sample()
            self.assertFalse(p._maybe_shutdown(cap))
        self.assertEqual(self.shutdown_calls, [])

    def test_bad_reading_is_ignored(self):
        self.bus.fail = True
        cls = _load_plugin(self.bus, self.shutdown_calls)
        p = cls()
        p.options = {'shutdown': 8}
        p.on_loaded()
        self.assertIsNone(p._capacity)
        p._stop.set()
        if p._thread:
            p._thread.join(timeout=2)


if __name__ == '__main__':
    unittest.main()
