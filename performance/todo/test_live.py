"""Offline checks for the live Todo launcher's schedule, controls and saved data."""
import contextlib
import io
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import async_bench as bench
import live


class LiveTests(unittest.TestCase):
    def setUp(self):
        self.controls = {"native-scratch": Path(live.__file__), "before-puro": Path(__file__)}

    def test_isolation(self):
        with patch.dict(os.environ, {"TODO_DATABASE_URL": "external", "PGHOSTADDR": "external",
                                     "PGSERVICE": "external", "TODO_PROBE_VECTORS": "scratch"}), \
                patch.object(live, "postgres", return_value="pg_config"), \
                patch.object(live.sp, "check_output", return_value="version"), \
                patch.object(live.platform, "system", return_value="Darwin"), \
                patch.object(live.platform, "machine", return_value="arm64"), \
                contextlib.redirect_stdout(io.StringIO()):
            live.configure()
            for key in ["TODO_DATABASE_URL", "PGHOSTADDR", "PGSERVICE", "TODO_PROBE_VECTORS"]:
                self.assertNotIn(key, os.environ)

    def test_balanced_rotation(self):
        for controls in (self.controls, {"native-scratch": self.controls["native-scratch"]}):
            args = live.options(False, False, controls)
            names = bench.variants_for(args)
            plan = list(bench.schedule(args))
            self.assertEqual(len(plan), len(bench.LEVELS) * len(names)**2)
            for name in controls:
                self.assertEqual(bench.server_command(name, args),
                                 [controls[name], "serve", "16", "native-puro"])
            for name in names:
                positions = [s["position"] for s in plan if s["connections"] == 1024 and s["variant"] == name]
                self.assertEqual(sorted(positions), list(range(1, len(names)+1)))

    def test_resume_and_verify(self):
        with tempfile.TemporaryDirectory() as work, patch.object(live, "OUT", Path(work)), \
                patch.dict(os.environ, TODO_DATABASE_URL=""), \
                patch.object(bench, "database", return_value=contextlib.nullcontext("private")), \
                patch.object(bench, "pg_path", return_value="17"), patch.object(bench, "sql"), \
                patch.object(bench, "EXE", Path(__file__)), patch.object(bench, "COMPILER", Path(__file__)), \
                patch.object(bench, "NATIVE_EXE", Path(bench.__file__)), \
                patch.object(bench, "measure") as measure, contextlib.redirect_stdout(io.StringIO()):
            args = live.options(True, False, self.controls)
            def result(dsn, name, count, args):
                return dict(ns_by_connection=[[10]*(7*args.cycles//count) for _ in range(count)],
                            elapsed_ns=1000000, peak_rss_bytes=65536, server_cpu_ms=1)
            measure.side_effect = [result(None, None, 1, args), KeyboardInterrupt()]
            with self.assertRaises(KeyboardInterrupt):
                bench.benchmark(args)
            resumed = live.options(False, True, self.controls)
            self.assertEqual(resumed.cycles, args.cycles)
            measure.side_effect = result
            directory = bench.benchmark(resumed)
            self.assertEqual(live.verify(directory, resumed), 12)
            self.assertEqual(measure.call_count, 13)
            raw = directory / "1-hyper-1-ns.json"
            data = json.loads(raw.read_text())
            data["elapsed_ns"] *= 2
            raw.write_text(json.dumps(data))
            with self.assertRaisesRegex(ValueError, "Invalid sample"):
                live.verify(directory, resumed)


if __name__ == "__main__":
    unittest.main()
