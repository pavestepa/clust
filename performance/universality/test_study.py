"""Portable checks of the independent result models and paired analysis."""
import gzip
import json
from pathlib import Path
import tempfile
import unittest

from corpus import archived_graph, csr, digest, oracle
from report import paired, validate


class Models(unittest.TestCase):
    def test_kv_observes_overwrites_and_deletes(self):
        # Both encoded keys refer to the same slot. A short tail is ignored.
        batch = (b'\xff\xff\x00\x02\xff\x0f\x00\x04'
                 b'\xff\xff\x01\x00\xff\xff\x02\xff\xff')
        self.assertEqual(oracle('kv', batch), 5 * 2 + 9 * 4)

    def test_maximum_frame_and_truncated_tail(self):
        batch = b'\x01\xff' + b'\xff' * 255 + b'\x01\x02\xff'
        self.assertEqual(oracle('mq', batch), 256 + 65025)

    def test_log_match_once_per_line(self):
        data = b'ERRORERROR\nERR\nOR\nEERROR'
        self.assertEqual(oracle('logs', data), 2)

    def test_world_wrap_and_odd_byte(self):
        self.assertEqual(oracle('world', bytes([255, 17, 1, 8, 77])), 31 + 2 * 17)

    def test_graph_discovery_order(self):
        data = csr([[1, 2], [2, 0, 0], [1], [3]], root=1)
        self.assertEqual(oracle('graph', data), 2 + 2 * 3 + 3 * 1)


class Replay(unittest.TestCase):
    def test_graph_digest_is_checked_before_measurement(self):
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work)
            data = csr([[1], [0]])
            raw = folder / 'graph.bin'
            raw.write_bytes(data)
            path = folder / 'graph.bin.gz'
            path.write_bytes(gzip.compress(data))
            fixture = dict(sha256=digest(raw), bytes=len(data), expected=oracle('graph', data))
            info = dict(graph={'nodes': 2}, fixtures={'graph': fixture})
            (folder / 'trial-t1.json').write_text(json.dumps(dict(build=info)))
            self.assertEqual(archived_graph(folder), (data, info['graph']))
            path.write_bytes(gzip.compress(data[:-1]))
            with self.assertRaises(ValueError):
                archived_graph(folder)


class Analysis(unittest.TestCase):
    def setUp(self):
        self.rows = [dict(test='kv', mode=mode, round=i+1, position=(i+j) % 2,
                          ns=100, peak_rss_bytes=1) for i in range(2)
                     for j, mode in enumerate(['off', 'puro'])]
        self.run_data = dict(complete=True, quick=False,
                             build=dict(binaries={'off': 'a', 'puro': 'b'}),
                             cases=dict(kv=dict(modes=['off', 'puro'], reps=1, rounds=2)),
                             samples=self.rows)

    def test_paired_ratios(self):
        def samples(*times):
            return [dict(ns=t) for t in times]

        # A ratio of aggregate medians would give 20 instead of two.
        self.assertEqual(paired(samples(2, 200, 201), samples(1, 100, 10))[0], 2)
        with self.assertRaises(ValueError):
            paired(samples(2), samples(2, 3))

    def test_complete_pairs(self):
        self.assertEqual(len(validate(self.run_data)['kv', 'puro']), 2)
        self.rows.pop()
        with self.assertRaises(ValueError):
            validate(self.run_data)

    def test_duplicate_position(self):
        self.rows[0]['position'] = 1
        with self.assertRaises(ValueError):
            validate(self.run_data)

    def test_unbalanced_order(self):
        self.rows[2]['position'], self.rows[3]['position'] = 0, 1
        with self.assertRaises(ValueError):
            validate(self.run_data)


if __name__ == '__main__':
    unittest.main()
