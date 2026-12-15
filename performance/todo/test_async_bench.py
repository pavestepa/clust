"""Matrix scheduling and report checks independent of PostgreSQL and TCP."""
import argparse
import contextlib
import csv
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

import async_bench as bench
import native_profile


class AsyncBenchmarkTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.args = argparse.Namespace(pool=16, connections=bench.LEVELS, cycles=1024, samples=5,
                                       warmup=1, native=False, profile_native=False, native_baseline=None, resume=None, results=Path(temp.name))

    def result(self, count):
        return dict(ns_by_connection=[[10] * (7 * self.args.cycles // count) for _ in range(count)],
                    elapsed_ns=1000000, peak_rss_bytes=65536, server_cpu_ms=5)

    def simulate(self, fail=False):
        def measure(dsn, name, count, args):
            self.assertEqual(dsn, "test")
            if fail and name == "hyper":
                raise RuntimeError("Interrupted")
            return self.result(count)

        with contextlib.ExitStack() as stack:
            stack.enter_context(patch.dict(os.environ, TODO_DATABASE_URL=""))
            stack.enter_context(patch.object(bench, "database", return_value=contextlib.nullcontext("test")))
            stack.enter_context(patch.object(bench, "sql"))
            stack.enter_context(patch.object(bench, "pg_path", return_value="test"))
            stack.enter_context(patch.object(bench, "EXE", Path(__file__)))
            stack.enter_context(patch.object(bench, "measure", side_effect=measure))
            stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
            bench.benchmark(self.args)

    def test_complete_rotation_and_latencies(self):
        self.simulate()
        directory, = self.args.results.iterdir()
        report = json.loads((directory / "results.json").read_text())
        self.assertEqual(report["status"], "complete")
        with (directory / "samples.csv").open() as f:
            self.assertEqual(len(list(csv.DictReader(f))), 125)
        self.assertEqual(len(list(directory.glob("*-ns.json"))), 125)
        for count in bench.LEVELS:
            for name in bench.VARIANTS:
                rows = [r for r in report["samples"] if r["connections"] == count and r["variant"] == name]
                self.assertEqual(sorted(r["position"] for r in rows), [1, 2, 3, 4, 5])
                self.assertTrue(all(r["pool"] == 16 and r["requests"] == 7168 for r in rows))

    def test_native_variants_are_balanced(self):
        self.args.native = True
        self.args.samples = 7
        self.args.connections = (16,)
        with patch.object(bench, "NATIVE_EXE", Path(__file__)):
            self.simulate()
        directory, = self.args.results.iterdir()
        report = json.loads((directory / "results.json").read_text())
        self.assertEqual(len(report["samples"]), 49)
        self.assertEqual(report["native_backend"], "kqueue")
        for name in bench.VARIANTS + bench.NATIVE:
            positions = [r["position"] for r in report["samples"] if r["variant"] == name]
            self.assertEqual(sorted(positions), list(range(1, 8)))
        self.assertIn("Native Clust PURO", (directory / "summary.md").read_text())

    def test_paired_native_builds(self):
        self.args.native = True
        self.args.native_baseline = Path(__file__)
        self.args.samples = 8
        self.args.connections = (1,)
        with patch.object(bench, "NATIVE_EXE", Path(bench.__file__)):
            self.simulate()
            for old, new in bench.BASELINE.items():
                self.assertEqual(bench.server_command(old, self.args), [Path(__file__), "serve", "16", new])
                self.assertEqual(bench.server_command(new, self.args), [bench.NATIVE_EXE, "serve", "16", new])
        directory, = self.args.results.iterdir()
        report = json.loads((directory / "results.json").read_text())
        self.assertNotEqual(report["native_sha256"], report["baseline_sha256"])
        self.assertEqual(len(report["samples"]), 32)
        for name in tuple(bench.BASELINE) + bench.NATIVE:
            positions = [r["position"] for r in report["samples"] if r["variant"] == name]
            self.assertEqual(sorted(positions), [1, 1, 2, 2, 3, 3, 4, 4])

    def test_profile_matches_client_and_ordinal_and_groups_same_tail_requests(self):
        result = {"ns_by_connection": [[20000, 30000], [40000, 16000000]]}
        fast = [1000] * 10
        slow = [1000, 0, 12000000, 0, 2000, 1000000, 300000, 900000, 0, 5000]
        rows = [(i, n, slow if i == 2 and n == 2 else fast) for n in range(3) for i in (2, 1)]
        native_profile.attach(result, (native_profile.STAGES, rows), 1)
        self.assertEqual(result["stages_ns_by_connection"], [[fast, fast], [fast, slow]])
        metrics = native_profile.summarize(result)
        self.assertEqual(metrics["over_15ms"], 1)
        self.assertEqual(metrics["tail_requests"], 1)
        self.assertEqual(metrics["pg_wait_tail_mean_us"], 1300)
        self.assertEqual(metrics["pool_p99_us"], 12000)
        self.assertEqual(metrics["other_queue_tail_mean_us"], 0)
        self.assertEqual(metrics["pg_queue_tail_mean_us"], 900)
        self.assertEqual(sum(metrics[k + "_tail_mean_us"] for k in native_profile.GROUPS), 16000)
        for bad in [rows[:-1], rows + rows, [(3, 0, fast)] + rows, rows[::-1]]:
            with self.assertRaises(ValueError):
                native_profile.attach(result, (native_profile.STAGES, bad), 1)
        slow[0] = -1
        with self.assertRaisesRegex(ValueError, "Invalid native stage"):
            native_profile.summarize(result)

    def test_profile_server_drains_pipe_and_excludes_warmup(self):
        self.args.profile_native = True
        self.args.timeout = 10
        self.assertEqual(bench.server_command("native-puro", self.args, 1),
                         [bench.PROFILE_EXE, "serve", "16", "native-puro", "1", "7175"])
        # Exercise a report larger than the pipe capacity with the actual child lifecycle.
        script = ("import json; print(12345, flush=True); "
                  f"print(json.dumps(({native_profile.STAGES!r}, "
                  "[(1, i, [1] * 10) for i in range(7175)])))")
        client = bench.sp.CompletedProcess([], 0, json.dumps(self.result(1)).encode())
        with patch.object(bench, "server_command", return_value=[sys.executable, "-c", script]), \
                patch.object(bench, "sql", return_value="0"), \
                patch.object(bench.sp, "run", return_value=client):
            result = bench.measure("test", "native-puro", 1, self.args)
        self.assertEqual(len(result["stages_ns_by_connection"][0]), 7168)
        self.assertEqual(native_profile.summarize(result)["tail_requests"], 72)

    def test_profile_reports_and_resume_validation(self):
        self.args.native = self.args.profile_native = True
        self.args.connections = (1, 16)
        self.args.cycles = 16
        self.args.samples = 2
        original = self.result

        def profiled(count):
            result = original(count)
            result.update(stage_names=list(native_profile.STAGES),
                          stages_ns_by_connection=[[[1] * 10 for _ in group]
                                                   for group in result["ns_by_connection"]])
            return result

        with patch.object(bench, "PROFILE_EXE", Path(__file__)), patch.object(self, "result", profiled):
            self.simulate()
        directory, = self.args.results.iterdir()
        report = json.loads((directory / "results.json").read_text())
        self.assertEqual(report["variants"], list(bench.NATIVE))
        self.assertEqual(len(report["samples"]), 8)
        self.assertIn("Slowest 1%", (directory / "summary.md").read_text())
        with (directory / "samples.csv").open() as f:
            self.assertIn("pool_tail_mean_us", next(csv.DictReader(f)))
        report["status"] = "incomplete"
        plan = list(bench.schedule(self.args))
        config = dict(profile_native=True, cycles=16)
        bench.validate_resume(directory, report, config, plan)
        report["samples"][0]["pg_queue_p99_us"] += 1
        with self.assertRaisesRegex(ValueError, "Checkpoint"):
            bench.validate_resume(directory, report, config, plan)

    def test_partial_run_keeps_verified_samples(self):
        with self.assertRaisesRegex(RuntimeError, "Interrupted"):
            self.simulate(fail=True)
        directory, = self.args.results.iterdir()
        report = json.loads((directory / "results.json").read_text())
        self.assertEqual(report["status"], "incomplete")
        sample, = report["samples"]
        self.assertTrue((directory / sample["raw"]).is_file())
        self.assertIn("incomplete", (directory / "summary.md").read_text())

    def test_resume_skips_verified_samples_and_rejects_bad_data(self):
        self.args.connections = (1, 16)
        self.args.samples = 1
        with self.assertRaises(RuntimeError):
            self.simulate(fail=True)
        self.args.resume, = self.args.results.iterdir()
        raw = self.args.resume / "1-axum-1-ns.json"
        original = raw.read_bytes()
        raw.write_text(json.dumps(self.result(16)))
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            self.simulate()
        raw.write_bytes(original)
        self.args.pool += 1
        with self.assertRaisesRegex(ValueError, "different pool"):
            self.simulate()
        self.args.pool -= 1
        with patch.object(self, "result", wraps=self.result) as generated:
            self.simulate()
            self.assertEqual(generated.call_count, 9)
        report = json.loads((self.args.resume / "results.json").read_text())
        self.assertEqual(report["status"], "complete")
        self.assertEqual(len(report["samples"]), 10)
        self.assertEqual(report["resumed_after_samples"], [1])
        self.assertEqual(raw.read_bytes(), original)
        with self.assertRaisesRegex(ValueError, "Only interrupted"):
            self.simulate()

    def test_address_exhaustion_retries_same_sample_with_a_bound(self):
        error = b'Error: Os { code: 49, kind: AddrNotAvailable, message: "no ports" }'
        with self.assertRaises(bench.LocalAddressUnavailable) as failure:
            bench.check_address_error(error, "Load generator")
        bench.check_address_error(b"Error: InvalidData", "Load generator")
        with patch.object(bench.time, "sleep") as sleep, patch.object(bench, "attempt") as attempt, \
                contextlib.redirect_stdout(io.StringIO()):
            attempt.side_effect = [failure.exception, self.result(1024)]
            result = bench.measure("test", "arm64", 1024, self.args)
            self.assertEqual(result, self.result(1024))
            sleep.assert_called_once_with(5)
            for call in attempt.call_args_list:
                self.assertEqual(call.args[:4], ("test", "arm64", 1024, self.args))
            attempt.reset_mock()
            attempt.side_effect = failure.exception
            with self.assertRaises(bench.LocalAddressUnavailable):
                bench.measure("test", "arm64", 1024, self.args)
            self.assertEqual(attempt.call_count, 5)
            attempt.reset_mock()
            attempt.side_effect = ValueError("Invalid response")
            with self.assertRaises(ValueError):
                bench.measure("test", "arm64", 1024, self.args)
            self.assertEqual(attempt.call_count, 1)

    def test_reject_incomplete_client_and_check_nearest_rank(self):
        result = self.result(16)
        result["ns_by_connection"][0].pop()
        with self.assertRaises(ValueError):
            bench.summarize(result, 16, self.args.cycles)
        result["ns_by_connection"] = [list(range(1, 101)) * 7]
        metrics = bench.summarize(result, 1, 100)
        self.assertEqual(metrics["p99_us"], 0.099)
        self.assertEqual(metrics["requests_per_second"], 700000)


if __name__ == "__main__":
    unittest.main()
