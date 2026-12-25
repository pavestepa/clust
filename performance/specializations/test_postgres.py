import contextlib
import csv
import io
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import postgres as pg


class PostgresStudy(unittest.TestCase):
    def test_rounds_balance_every_server_position(self):
        args = pg.options([])
        plan = list(pg.schedule(args))
        for count in args.connections:
            for name in pg.LABELS:
                positions = [case['position'] for case in plan
                             if case['connections'] == count and case['mode'] == name]
                self.assertEqual(sorted(positions), list(range(1, len(pg.LABELS) + 1)))
        with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
            pg.options(['--cycles', '13', '--connections', '8'])

    def test_stats_wait_for_backend_flush_and_reject_dirty_or_unused_store(self):
        with patch.object(pg.async_bench, 'sql', side_effect=['0|0|0|0', '0|17|34|17']), \
                patch.object(pg.time, 'sleep'):
            self.assertEqual(pg.write_counts('private', 17), dict(inserts=17, updates=34, deletes=17))
        for state in ['1|17|34|16', '0|0|0|0', '0|16|32|16']:
            with patch.object(pg.async_bench, 'sql', return_value=state), \
                    patch.object(pg.time, 'monotonic', side_effect=[0, 6]), \
                    self.assertRaises(RuntimeError):
                pg.write_counts('private', 17)

    def test_quick_run_routes_variants_and_checks_warmup(self):
        paths = {name: Path(__file__) for name in pg.LABELS}
        seen = []

        def sample(host, exe, variant, n, cycles, **kwargs):
            self.assertEqual(pg.pairs.ENV['TODO_PAIR_DATABASE'], 'private-test-dsn')
            self.assertEqual(pg.pairs.ENV['TODO_PAIR_POOL'], '4')
            seen.append(variant)
            return dict(rps=7 * cycles, elapsed_ns=10**9, p50_us=1, p95_us=2, p99_us=3,
                        server_cpu_ms=1, peak_rss_bytes=512)

        with tempfile.TemporaryDirectory() as work, patch.dict(os.environ, TODO_DATABASE_URL=''), \
                patch.object(pg, 'build', return_value=paths), \
                patch.object(pg, 'pg_path', return_value='16'), \
                patch.object(pg, 'database', return_value=contextlib.nullcontext('private-test-dsn')), \
                patch.object(pg.pairs, 'COMPILER', Path(__file__)), patch.object(pg.pairs, 'ENV', {}), \
                patch.object(pg.pairs, 'sample', side_effect=sample), \
                patch.object(pg.async_bench, 'sql'), patch.object(pg, 'write_counts', return_value={}) as writes, \
                contextlib.redirect_stdout(io.StringIO()):
            args = pg.options(['--quick', '--pool', '4', '--results', work])
            pg.execute(args)
            self.assertEqual(pg.pairs.ENV, {})
            self.assertCountEqual(seen, ['native-puro'] * 8 + ['hyper', 'arm64'] * 2)
            self.assertEqual([x.args[1] for x in writes.call_args_list], [65] * 6 + [80] * 6)
            directory, = Path(work).iterdir()
            result = (directory / 'results.json').read_text()
            self.assertNotIn('private-test-dsn', result)
            self.assertEqual(json.loads(result)['status'], 'complete')
            self.assertIn('Hyper + ARM64 codec', (directory / 'summary.md').read_text())
            self.assertEqual(len(list(csv.DictReader((directory / 'samples.csv').read_text().splitlines()))), 12)

    def test_failure_leaves_no_ranking(self):
        with tempfile.TemporaryDirectory() as work, patch.dict(os.environ, TODO_DATABASE_URL=''), \
                patch.object(pg, 'build', return_value={}), patch.object(pg, 'pg_path', return_value='16'), \
                patch.object(pg.pairs, 'COMPILER', Path(__file__)), \
                patch.object(pg, 'database', return_value=contextlib.nullcontext('private-test-dsn')), \
                patch.object(pg, 'measure', side_effect=RuntimeError('bad reply')), \
                contextlib.redirect_stdout(io.StringIO()):
            with self.assertRaisesRegex(RuntimeError, 'bad reply'):
                pg.execute(pg.options(['--quick', '--results', work]))
            directory, = Path(work).iterdir()
            self.assertEqual(json.loads((directory / 'results.json').read_text())['status'], 'incomplete')
            self.assertFalse((directory / 'summary.md').exists())


if __name__ == '__main__':
    unittest.main()
