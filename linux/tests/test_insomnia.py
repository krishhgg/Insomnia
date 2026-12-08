"""Tests for insomnia's rules and its session loop. Nothing here touches the real network or power settings."""
import importlib.machinery
import importlib.util
import os
import tempfile
import unittest
from unittest import mock

PATH = os.path.join(os.path.dirname(__file__), "..", "bin", "insomnia")
loader = importlib.machinery.SourceFileLoader("insomnia", PATH)
spec = importlib.util.spec_from_loader("insomnia", loader)
ins = importlib.util.module_from_spec(spec)
loader.exec_module(ins)

CFG = {"hotspot": "Phone", "weak_signal": 30, "strikes": 3, "interval": 20, "min_battery": 15, "max_temp": 90}


class Duration(unittest.TestCase):
    def test_forms(self):
        self.assertEqual(ins.parse_duration("4"), 4)
        self.assertEqual(ins.parse_duration("4h"), 4)
        self.assertEqual(ins.parse_duration("90m"), 1.5)
        self.assertEqual(ins.parse_duration("1h30m"), 1.5)
        self.assertEqual(ins.parse_duration("2.5h"), 2.5)

    def test_rejects(self):
        for bad in ("", "0", "abc", "h", "-1", "8d", "200"):
            with self.assertRaises(ValueError, msg=bad):
                ins.parse_duration(bad)


class Config(unittest.TestCase):
    def write(self, text):
        f = tempfile.NamedTemporaryFile("w", suffix=".ini", delete=False)
        f.write(text)
        f.close()
        self.addCleanup(os.unlink, f.name)
        return f.name

    def test_defaults_when_missing(self):
        cfg = ins.load_config("/nonexistent/config.ini")
        self.assertEqual(cfg["hotspot"], "")
        self.assertEqual(cfg["strikes"], 3)

    def test_reads_values(self):
        cfg = ins.load_config(self.write("[insomnia]\nhotspot = My Phone\nstrikes = 5\n"))
        self.assertEqual((cfg["hotspot"], cfg["strikes"]), ("My Phone", 5))

    def test_rejects_bad_values(self):
        for text in ("[insomnia]\nstrikes = 0\n", "[insomnia]\ninterval = fast\n", "[insomnia]\nmax_temp = 500\n"):
            with self.assertRaises(ValueError, msg=text):
                ins.load_config(self.write(text))


class Parsing(unittest.TestCase):
    def test_escaped_colons(self):
        self.assertEqual(ins.split_terse(r"yes:70:Cafe\: Guest", 3), ["yes", "70", "Cafe: Guest"])
        self.assertEqual(ins.split_terse(r"a\\b:802-11-wireless", 2), ["a\\b", "802-11-wireless"])
        self.assertIsNone(ins.split_terse("only-one", 2))

    def test_wifi_now(self):
        out = "no:40:Other\nyes:72:Home\\:5G\n"
        with mock.patch.object(ins, "sh", return_value=out):
            self.assertEqual(ins.wifi_now(), ("Home:5G", 72))
        with mock.patch.object(ins, "sh", return_value=""):
            self.assertEqual(ins.wifi_now(), (None, 0))

    def test_active_connection_name(self):
        out = "Wired 1:802-3-ethernet\nHome profile:802-11-wireless\n"
        with mock.patch.object(ins, "sh", return_value=out):
            self.assertEqual(ins.active_wifi_connection(), "Home profile")


class Rules(unittest.TestCase):
    def test_strikes(self):
        self.assertEqual(ins.next_strikes(2, 80, True, False, 30), 0)
        self.assertEqual(ins.next_strikes(2, 10, True, False, 30), 3)
        self.assertEqual(ins.next_strikes(0, 80, False, False, 30), 1)
        self.assertEqual(ins.next_strikes(2, 5, True, True, 30), 0)  # weak hotspot that works is fine
        self.assertEqual(ins.next_strikes(2, 90, False, True, 30), 3)  # hotspot without internet is bad

    def test_decide(self):
        vis = {"Home", "Phone"}
        self.assertIsNone(ins.decide(2, 3, False, "Phone", "Home", vis))
        self.assertEqual(ins.decide(3, 3, False, "Phone", "Home", vis), "hotspot")
        self.assertEqual(ins.decide(3, 3, False, "Phone", "Home", {"Home"}), "wait")
        self.assertEqual(ins.decide(3, 3, True, "Phone", "Home", vis), "home")
        self.assertEqual(ins.decide(3, 3, True, "Phone", None, vis), "wait")
        self.assertEqual(ins.decide(3, 3, False, "", "Home", vis), "wait")

    def test_battery(self):
        self.assertTrue(ins.battery_low([("Discharging", 10)], 15))
        self.assertFalse(ins.battery_low([("Charging", 10)], 15))
        self.assertFalse(ins.battery_low([("Discharging", 50)], 15))
        self.assertFalse(ins.battery_low([], 15))

    def test_hottest(self):
        self.assertEqual(ins.hottest([45.0, 0.0, 61.5, 999.0]), 61.5)
        self.assertIsNone(ins.hottest([0.0, -5.0]))


class Session(unittest.TestCase):
    """Drive run() with fake readings: weak Wi-Fi -> hotspot, then back home when the session ends."""

    def test_switches_to_hotspot_and_back(self):
        on = {"ssid": "Home"}
        ups = []

        def bring_up(name):
            ups.append(name)
            on["ssid"] = "PhoneSSID" if name == "Phone" else "Home"
            return True

        stops = iter([None] * 4 + ["time is up"])
        with mock.patch.multiple(
            ins,
            stop_reason=lambda end, cfg: next(stops),
            wifi_now=lambda: (on["ssid"], 10 if on["ssid"] == "Home" else 60),
            online=lambda: on["ssid"] != "Home",
            ssid_of=lambda c: "PhoneSSID" if c == "Phone" else "",
            active_wifi_connection=lambda: "Home profile",
            visible_ssids=lambda: {"Home", "PhoneSSID"},
            bring_up=bring_up,
            log=lambda m: None,
        ), mock.patch("time.sleep"):
            ins.run(1, dict(CFG))
        # three bad checks, then the hotspot; at the end it returns to the saved connection name
        self.assertEqual(ups, ["Phone", "Home profile"])

    def test_stop_signal_reports_stopped(self):
        lines = []
        with mock.patch.multiple(ins, stop_reason=mock.Mock(side_effect=SystemExit(0)),
                                 log=lines.append), mock.patch("time.sleep"):
            with self.assertRaises(SystemExit):
                ins.run(1, dict(CFG, hotspot=""))
        self.assertIn("insomnia ended (stopped)", lines[-1])

    def test_no_hotspot_configured_never_switches(self):
        stops = iter([None] * 5 + ["time is up"])
        bring = mock.Mock()
        with mock.patch.multiple(ins, stop_reason=lambda e, c: next(stops), bring_up=bring,
                                 wifi_now=mock.Mock(), log=lambda m: None), mock.patch("time.sleep"):
            ins.run(1, dict(CFG, hotspot=""))
        bring.assert_not_called()

    def test_ends_on_heat(self):
        with mock.patch.object(ins, "read_temps", return_value=[95.0]), \
                mock.patch.object(ins, "read_batteries", return_value=[]):
            self.assertIn("too hot", ins.stop_reason(10**12, CFG))


if __name__ == "__main__":
    unittest.main()
