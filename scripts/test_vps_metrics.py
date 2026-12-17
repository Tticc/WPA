"""Check the live API's JSON shape against the Foundation-only client model."""
from pathlib import Path
import shutil
import subprocess
import unittest


class VPSMetricsTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swift"), "Swift interpreter unavailable")
    def test_snapshot_and_partial_history(self):
        model = Path(__file__).resolve().parents[1] / "ios/WPA/Models/VPSMetrics.swift"
        program = model.read_text(encoding="utf-8") + r'''
let json = """
{"download":5509,"upload":4785,"cpu":2,"memory":41.79,"disk":18.92,
 "traffic":{"quota":2000000000000,"rx":250000000000,"tx":750000000000,
 "updatedAt":1797515160,"partial":true,
 "days":[{"date":"2026-12-01","rx":null,"tx":null}]}}
"""
let data = try JSONDecoder().decode(VPSMetrics.self, from: Data(json.utf8))
let usage = data.traffic!
precondition(usage.days[0].rx == nil && usage.days[0].label == "12/01")
precondition(usage.fraction == 0.5 && usage.remaining == 1e12)
precondition(VPSMetrics.size(usage.used) == "1 TB")
let over = json.replacingOccurrences(of: "2000000000000", with: "500000000000")
let extra = try JSONDecoder().decode(VPSMetrics.self, from: Data(over.utf8))
precondition(extra.traffic?.fraction == 2 && extra.traffic?.remaining == 0)
let live = #"{"download":1,"upload":2,"cpu":0,"memory":50,"disk":10,"traffic":null}"#
let snapshot = try JSONDecoder().decode(VPSMetrics.self, from: Data(live.utf8))
precondition(snapshot.traffic == nil && snapshot.upload == 2)
'''
        subprocess.run(["swift", "-swift-version", "5", "-"], input=program.encode(), check=True, timeout=60)
