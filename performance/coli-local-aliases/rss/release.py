"""Observe unmodified Darwin CLIs, alternating the first compiler in each pair."""
import argparse
import csv
import ctypes
import os
from pathlib import Path
import subprocess as sp
import tempfile
import time

WORK = Path('target/aliases').resolve()
TMP = WORK / 'rss'
SOURCE = WORK / 'package/smoke_overlay.cl'
ARGS = ['check', SOURCE, '--release', '--overflow-checks=on']


def measure(observe, tag, pair, position):
    exe = WORK / tag / 'clust'
    samples = []
    values = (ctypes.c_uint64 * 3)()
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
        start = time.monotonic_ns()
        with sp.Popen([exe, *ARGS], stdout=out, stderr=err, stdin=sp.DEVNULL) as child:
            while True:
                if observe(child.pid, values) == 0:
                    samples.append((time.monotonic_ns() - start, *values))
                pid, status, usage = os.wait4(child.pid, os.WNOHANG)
                if pid:
                    child.returncode = os.waitstatus_to_exitcode(status)
                    break
                time.sleep(0.01)
        out.seek(0)
        err.seek(0)
        assert not child.returncode and out.read() == b'type check passed\n' and not err.read()
    assert samples and samples[-1][3] > 0
    peak = max(samples, key=lambda x: x[1])
    with (TMP / f'release-{pair}-{tag}.csv').open('w') as stream:
        writer = csv.writer(stream, lineterminator='\n')
        writer.writerow(['ns', 'rss', 'footprint', 'peak_footprint'])
        writer.writerows(samples)
    return dict(pair=pair, position=position, tag=tag, peak_rss=usage.ru_maxrss,
                sampled_rss=peak[1], footprint_at_sample=peak[2],
                peak_footprint=max(x[3] for x in samples), minor_faults=usage.ru_minflt,
                major_faults=usage.ru_majflt, samples=len(samples))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--pairs', type=int, default=12)
    args = parser.parse_args()
    TMP.mkdir(exist_ok=True)
    lib = TMP / 'observe.dylib'
    sp.run(['clang', '-O2', '-dynamiclib', Path(__file__).with_name('observe.c'), '-o', lib], check=True)
    observe = ctypes.CDLL(str(lib)).observe
    observe.argtypes = [ctypes.c_int, ctypes.POINTER(ctypes.c_uint64)]
    with (TMP / 'release.csv').open('w') as stream:
        for i in range(args.pairs):
            order = ('old', 'new') if i % 2 == 0 else ('new', 'old')
            for pos, tag in enumerate(order):
                row = measure(observe, tag, i + 1, pos + 1)
                if not i and not pos:
                    writer = csv.DictWriter(stream, row.keys(), lineterminator='\n')
                    writer.writeheader()
                writer.writerow(row)
                stream.flush()
