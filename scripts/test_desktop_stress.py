"""Offline checks for the stress runner. No Android device or Swift build required."""
import asyncio
import csv
import json
from pathlib import Path
from runpy import run_path
import tempfile
import unittest

from desktop_stress_report import summarize, html_report

runner = run_path(str(Path(__file__).with_name("desktop-stress.py")))


class RelayTests(unittest.IsolatedAsyncioTestCase):
    def test_plan(self):
        for duration in (100, 329, 330, 659, 660, 720, 3601, 86400):
            stages = runner["plan"](duration, False)
            self.assertEqual(sum(s["seconds"] for s in stages), duration)
            self.assertEqual([s["name"] for s in stages],
                             ["baseline", "weak", "severe", "bursts", "recovery"] * max(1, duration // 330))
            self.assertEqual(runner["plan"](duration, True), [{"name": "baseline", "seconds": duration}])

    async def test_relay_preserves_stream_and_terminates_on_reset(self):
        class Writer:
            def __init__(self):
                self.data = bytearray()

            def write(self, data):
                self.data.extend(data)

            async def drain(self):
                pass

        relay = runner["Relay"](None, None)
        relay.phase = "weak"
        stream = asyncio.StreamReader()
        writer = Writer()
        data = bytes(range(256)) * 100
        stream.feed_data(data)
        stream.feed_eof()
        await asyncio.wait_for(relay.pipe(stream, writer, True), 2)
        self.assertEqual(writer.data, data)
        self.assertEqual(relay.rx, len(data))
        reset = asyncio.StreamReader()
        reset.set_exception(ConnectionResetError())
        await asyncio.wait_for(relay.pipe(reset, writer, False), 2)
        self.assertEqual(relay.tx, 0)


class ReportTests(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.path = Path(d.name)
        stages = runner["plan"](720, False)
        (self.path / "plan.json").write_text(json.dumps(stages))
        self.rows = []
        probes, wire = [], []
        for phase in stages:
            name = phase["name"]
            for i in range(phase["seconds"]):
                sec = len(self.rows) + 1
                pct = 100 if name == "baseline" or (name == "recovery" and i >= 9) else 10
                self.rows.append(dict(sec=sec, phase=name, percent=pct, front_bps=pct * 100, back_bps=pct * 40,
                                      rss_mib=100, threads=20, fd=12, limited=int(pct < 50), warning=0, trend_samples=21,
                                      video_fps=20, decode_fps=18, gap_ms=80, video_mbps=0.8))
                wire.append(dict(sec=sec+5, phase=name, rx_bytes=sec*125000))
                if i % 2 == 0:
                    timeout = name == "severe" and i == 0
                    probes.append(dict(sec=sec-0.1, phase=name, jitter_ms=1,
                                       rtt_ms=None if timeout else (400 if name == "severe" else 20)))
        self.write("wire", wire)
        self.write("probes", probes)
        self.write("samples", self.rows)

    def write(self, name, rows):
        with (self.path / (name + ".csv")).open("w", newline="") as file:
            writer = csv.DictWriter(file, fieldnames=rows[0])
            writer.writeheader()
            writer.writerows(rows)

    def test_cycles_timeouts_and_confirmation(self):
        # Probe requests are not encoder acknowledgements. Wait for both.
        self.rows[189]["back_bps"] = 400
        self.write("samples", self.rows)
        result, samples, probes = summarize(self.path)
        self.assertFalse(result["issues"])
        stages = result["phases"]
        self.assertEqual(stages[2]["timeouts"], 1)
        self.assertEqual(stages[2]["rtt_p50_ms"], 400)
        self.assertEqual(stages[4]["confirmed_100_s"], 11)
        self.assertEqual(stages[9]["confirmed_100_s"], 10)
        self.assertEqual(stages[9]["wire_mbps"], 1)
        self.assertIn("<svg", html_report(result, samples, probes))

    def test_stuck_rate_stalled_video_and_growth_cannot_pass(self):
        for r in self.rows[:360]:
            if r["phase"] == "recovery":
                r.update(front_bps=0, warning=1, gap_ms=4000)
        self.write("samples", self.rows)
        result, _, _ = summarize(self.path)
        self.assertIsNone(result["phases"][4]["confirmed_90_s"])
        for pattern in ("90%", "资源告警", "未解码"):
            self.assertTrue(any(pattern in issue for issue in result["issues"]))

    def test_android_samples_distinguish_a_step_from_continued_growth(self):
        servers = [dict(sec=i*30, servers=2, rss_mib=200 if i else 5, threads=42, fd=90, changed=0)
                   for i in range(21)]
        self.write("android", servers)
        self.assertFalse(summarize(self.path)[0]["issues"])
        for i, server in enumerate(servers):
            server["fd"] += i * 2
        self.write("android", servers)
        self.assertTrue(any("fd" in s for s in summarize(self.path)[0]["issues"]))

    def test_incomplete_run(self):
        self.write("samples", self.rows[:-1])
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            summarize(self.path)
