import json
import sys
import tempfile
import threading
import unittest
from datetime import date
from http.client import HTTPConnection
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import wpa_server as bs


class MonitorTests(unittest.TestCase):
    def test_monitor_route(self):
        with tempfile.TemporaryDirectory() as tmp:
            server, store = bs.create_server("127.0.0.1", 0, str(Path(tmp) / "test.db"), "")
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            conn = HTTPConnection(*server.server_address, timeout=5)
            try:
                with patch.object(bs, "vps_monitor", create=True) as monitor:
                    monitor.snapshot.return_value = {"download": 15, "traffic": None}
                    conn.request("GET", "/api/vps")
                    response = conn.getresponse()
                    self.assertEqual(response.status, 200)
                    self.assertEqual(json.load(response), monitor.snapshot.return_value)
                    self.assertIsNone(response.getheader("Access-Control-Allow-Origin"))
                    self.assertEqual(response.getheader("Cache-Control"), "no-store")
                    monitor.snapshot.side_effect = OSError("private path")
                    conn.request("GET", "/api/vps")
                    response = conn.getresponse()
                    self.assertEqual(response.status, 503)
                    self.assertNotIn(b"private path", response.read())
            finally:
                conn.close()
                server.shutdown()
                server.server_close()
                server.vocab_store.close()
                store.close()

    def test_history_excludes_previous_month_and_preserves_missing_days(self):
        import vps_monitor as vps
        def row(month, day, rx, tx):
            return {"date": {"year": 2026, "month": month, "day": day}, "rx": rx, "tx": tx}
        data = {"updated": {"timestamp": 123}, "traffic": {"day": [
            row(12, 3, 0, 0), row(11, 30, 200, 120), row(12, 1, 10, 5)
        ]}}
        usage = vps.history(data, date(2026, 12, 3))
        self.assertEqual((usage["rx"], usage["tx"]), (10, 5))
        self.assertEqual(len(usage["days"]), 30)
        self.assertEqual(usage["days"][-4]["rx"], 200)
        self.assertIsNone(usage["days"][-2]["rx"])
        self.assertEqual(usage["days"][-1]["rx"], 0)
        self.assertTrue(usage["partial"])
        self.assertEqual(usage["quota"], 2_000_000_000_000)

    def test_month_31st_includes_first_day_outside_chart(self):
        import vps_monitor as vps
        data = {"updated": {"timestamp": 123}, "traffic": {"day": [
            {"date": {"year": 2026, "month": 12, "day": day}, "rx": 10, "tx": 20}
            for day in range(1, 32)
        ]}}
        usage = vps.history(data, date(2026, 12, 31))
        self.assertEqual(usage["rx"] + usage["tx"], 930)
        self.assertEqual(usage["days"][0]["date"], "2026-12-02")
        self.assertFalse(usage["partial"])
        self.assertIsNone(vps.history(data, date(2027, 1, 1)))

    def test_rates_and_hardware_without_vnstat(self):
        import vps_monitor as vps
        with (patch.object(vps, "interface", return_value="eth0"),
              patch.object(vps, "sample", side_effect=[(1, 100, 80, 400, 600), (1.5, 120, 95, 900, 625)]),
              patch.object(vps.time, "sleep"),
              patch.object(vps, "memory_usage", return_value=80),
              patch.object(vps.shutil, "disk_usage", return_value=(1000, 400, 600)),
              patch.object(vps.subprocess, "check_output", side_effect=FileNotFoundError)):
            result = vps.snapshot()
        self.assertEqual((result["download"], result["upload"]), (1000, 50))
        self.assertEqual((result["cpu"], result["memory"], result["disk"]), (25, 80, 40))
        self.assertIsNone(result["traffic"])

    def test_linux_counters(self):
        import vps_monitor as vps
        def fixture(path, *args, **kwargs):
            return {
                "route": "Iface Destination Gateway Flags\neth0 00000000 00000001 0003\n",
                "stat": "cpu  10 2 8 65 5 4 1 5 8 2\ncpu0  1 2",
                "meminfo": "MemTotal: 1000 kB\nMemAvailable: 300 kB\n",
                "rx_bytes": "14000", "tx_bytes": "6123",
            }[path.name]
        with patch.object(Path, "read_text", fixture):
            self.assertEqual(vps.interface(), "eth0")
            self.assertEqual(vps.sample("eth0")[1:], (100, 70, 14000, 6123))
            self.assertEqual(vps.memory_usage(), 70)
