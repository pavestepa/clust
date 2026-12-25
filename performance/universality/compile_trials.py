"""Measure checked native compilation of the five kernels as one module."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
from statistics import median
import subprocess as sp
import tempfile
import time

from build import COMPILER
from compare_trials import RUNS
from corpus import OUT, ROOT, digest
from report import paired, validate


def measure(binary, flags, expected):
    env = {k: v for k, v in os.environ.items() if not k.startswith('CLUST_')}
    env.update(CLUST_RUSTC='/missing', CLUST_CARGO='/missing')
    if flags is not None:
        env.update(CLUST_PURO='optimize', CLUST_PURO_TRIALS=flags)
    cmd = [binary, 'emit-llvm', OUT / 'puro.cl', '--release', '--overflow-checks=on']
    with tempfile.TemporaryFile(dir=OUT) as out:
        start = time.monotonic_ns()
        with sp.Popen(cmd, cwd=ROOT, env=env, stdout=out) as p:
            _, status, usage = os.wait4(p.pid, 0)
            ns = time.monotonic_ns() - start
            p.returncode = os.waitstatus_to_exitcode(status)
            if p.returncode:
                raise sp.CalledProcessError(p.returncode, cmd)
        out.seek(0)
        if hashlib.sha256(out.read()).hexdigest() != expected:
            raise ValueError(f'Unexpected LLVM module from {binary} for {flags}')
    return dict(ns=ns, rss_bytes=usage.ru_maxrss,
                cpu_us=round(1e6 * (usage.ru_utime + usage.ru_stime)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--before', type=Path, help='optional original compiler executable')
    parser.add_argument('--default', action='store_true',
                        help='time the policy comparison from trials.py default')
    args = parser.parse_args()
    if platform.system() != 'Darwin':
        parser.error('RSS is recorded in Darwin units')
    if args.default:
        data = json.loads((OUT / 'trial-default.json').read_text())
        validate(data)
        review = data['build']
        variants = review['clust']
        flags = {'puro': '', 'default': None, 'with-t5': variants['with-t5']['flags']}
    else:
        review = json.loads((OUT / 'release-check.json').read_text())
        variants = review['variants']
        flags = {'puro': '', **{m: m.replace('-', ',') for m in RUNS}}
    if review['compiler'] != digest(COMPILER):
        parser.error('Verify the current release compiler first')
    modes = list(flags)
    if args.before:
        modes.insert(0, 'before')
        flags['before'] = None if args.default else ''
    observations = {m: [] for m in modes}
    rotations = 4 if args.default else 2
    for r in range(rotations * len(modes) + 1):
        for pos in range(len(modes)):
            m = modes[(r + pos) % len(modes)]
            ir = variants['puro' if m == 'before' else m]['ir_sha256']
            sample = measure(args.before.resolve() if m == 'before' else COMPILER,
                             flags[m], ir)
            if r:
                observations[m].append(dict(round=r, position=pos, **sample))
    summary = {}
    for m, rows in observations.items():
        summary[m] = dict(ms=round(median(r['ns'] for r in rows) / 1e6, 3),
                          rss_mib=round(median(r['rss_bytes'] for r in rows) / 2**20, 3),
                          throughput_ratio_to_puro=paired(observations['puro'], rows))
        print(m, summary[m])
    report = dict(compiler=review['compiler'], before=digest(args.before) if args.before else None,
                  source=digest(OUT / 'puro.cl'), summary=summary, observations=observations)
    path = OUT / ('compilation-default.json' if args.default else 'compilation.json')
    path.write_text(json.dumps(report, indent=2) + '\n')


if __name__ == '__main__':
    main()
