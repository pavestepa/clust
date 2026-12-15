"""Check persistence and input rotation without binding a socket or starting PostgreSQL."""
import argparse
import contextlib
import csv
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import compare


class BenchmarkTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)
        self.args = argparse.Namespace(rounds=32, samples=5, postgres=True, pipes=False,
                                       results=self.directory / "results", arm64=True)
        self.variants = {name: (Path(__file__), 1.0) for name in compare.reports.LABELS}

    def run_measurements(self, fail_at=None):
        calls = []

        def measure(name, requests, expected, tcp, *, executable, metrics, dsn):
            self.assertTrue(tcp)
            self.assertEqual(len(requests), len(expected))
            self.assertEqual(len(requests), 164)
            if len(calls) == fail_at:
                raise RuntimeError("interrupted")
            calls.append(name)
            metrics.update(requests=82, elapsed_ms=1, **{k: len(calls) for k in compare.reports.METRICS})
            return [1000] * 82

        with patch.object(compare, "database", return_value=contextlib.nullcontext("secret")), \
                patch.object(compare, "pg_path", return_value="test"), \
                patch.object(compare, "measure", side_effect=measure), \
                contextlib.redirect_stdout(io.StringIO()):
            compare.benchmark(self.directory, self.variants, self.args)

    def verify_files(self, count, status):
        directory, = self.args.results.iterdir()
        report = (directory / "results.json").read_text()
        self.assertNotIn("secret", report)
        data = json.loads(report)
        self.assertEqual(data["status"], status)
        self.assertEqual(len(list(directory.glob("*-ns.json"))), count)
        with (directory / "samples.csv").open() as source:
            self.assertEqual(len(list(csv.DictReader(source))), count)
        self.assertIn(f"**{status}**", (directory / "summary.md").read_text())
        return data

    def test_five_balanced_rounds(self):
        self.run_measurements()
        report = self.verify_files(25, "complete")
        for result in report["variants"].values():
            self.assertEqual(sorted(s["position"] for s in result["samples"]), [1, 2, 3, 4, 5])

    def test_incomplete_run_keeps_verified_samples(self):
        with self.assertRaises(RuntimeError):
            self.run_measurements(fail_at=3)
        self.verify_files(3, "incomplete")


if __name__ == "__main__":
    unittest.main()
