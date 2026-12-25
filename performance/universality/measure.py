"""Run paired, rotating comparisons serially on Darwin arm64."""
import argparse
import json
import os
import platform
import sys
import subprocess as sp
import time

import build
from corpus import HERE, NAMES, OUT, ROOT, digest, stream_fixture


def cached_build():
    info = json.loads((OUT / 'build.json').read_text())
    hashes = {ROOT / k: v for k, v in info['sources'].items()}
    hashes[build.COMPILER] = info['compiler']
    hashes.update({OUT / k: v for k, v in info['binaries'].items()})
    hashes.update({OUT / (k + '.bin'): v['sha256'] for k, v in info['fixtures'].items()})
    for path, want in hashes.items():
        if digest(path) != want:
            raise RuntimeError(f'{path} changed. Run again without --reuse')
    return info


def stream(reuse):
    data = OUT / 'stream.bin'
    meta = OUT / 'stream.json'
    if reuse and data.exists() and meta.exists():
        info = json.loads(meta.read_text())
        if digest(data) == info['sha256'] and data.stat().st_size == 1 << 30:
            return info
    info = stream_fixture(data)
    meta.write_text(json.dumps(info) + '\n')
    return info


def plan(quick, gib):
    tests = {}

    def add(name, kernel, op, reps, modes):
        if quick and op != 'stream':
            reps = max(1, reps // 32)
        rounds = 1 if quick else len(modes) * (1 if op == 'stream' else 2)
        tests[name] = dict(kernel=kernel, op=op, reps=reps, modes=modes, rounds=rounds)

    for name, count in zip(NAMES, [24576, 24576, 48, 128, 2048]):
        modes = build.MODES + build.EXTRA[:2]
        if name == 'logs':
            modes.append('direct')
        add(name, name, 'cpu', count, modes)
    for name in ['socket', 'oneshot', 'handoff', 'copy']:
        add(name, 'kv' if name in ('socket', 'oneshot') else 'mq', name, 8192, build.MODES)
    if gib:
        add('stream', 'logs', 'stream', 256, build.MODES + ['direct'])
    return tests


def sample(case, mode, info, big):
    kernel = case['kernel']
    inp = 'stream' if case['op'] == 'stream' else case.get('fixture', kernel)
    expected = (big if inp == 'stream' else info['fixtures'][inp])['expected']
    cmd = [OUT / mode, case['op'], OUT / (inp + '.bin'), str(NAMES.index(kernel)),
           str(case['reps']), str(expected)]
    # Only one integer on stdout. wait4 reports each child's own CPU and RSS.
    with sp.Popen(cmd, stdout=sp.PIPE, cwd=ROOT) as p:
        deadline = time.monotonic() + 60
        while True:
            pid, status, usage = os.wait4(p.pid, os.WNOHANG)
            if pid:
                p.returncode = os.waitstatus_to_exitcode(status)
                break
            if time.monotonic() > deadline:
                p.kill()
                raise TimeoutError(cmd)
            time.sleep(.002)
        if p.returncode:
            raise sp.CalledProcessError(p.returncode, cmd)
        ns = int(p.stdout.read())
    assert ns > 0
    return dict(ns=ns, peak_rss_bytes=usage.ru_maxrss,
                cpu_us=round(1e6 * (usage.ru_utime + usage.ru_stime)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reuse', action='store_true', help='verify and reuse a previous build')
    parser.add_argument('--quick', action='store_true', help='smoke test with one measured round')
    parser.add_argument('--gib', action='store_true', help='include a 1 GiB log file')
    args = parser.parse_args()
    if not __debug__ or platform.system() != 'Darwin' or platform.machine() != 'arm64':
        raise RuntimeError('Use Darwin arm64 with Python assertions enabled')
    info = cached_build() if args.reuse else build.build()
    big = stream(args.reuse) if args.gib else None
    tests = plan(args.quick, args.gib)
    out = OUT / ('quick.json' if args.quick else 'samples.json')
    rotate(info, big, tests, out, args.quick)


def rotate(info, big, tests, out, quick):
    result = dict(complete=False, quick=quick, build=info, stream=big, cases=tests,
                  runner=digest(HERE / 'measure.py'), samples=[])

    def save():
        tmp = out.with_suffix('.tmp')
        tmp.write_text(json.dumps(result, separators=(',', ':')) + '\n')
        tmp.replace(out)

    result['environment'] = dict(base=sp.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip(),
                                 python=sys.version.split()[0], host=platform.platform())
    save()
    # Discard round zero. Reverse the case order on alternate rounds and
    # rotate the first implementation through every position in each case.
    count = max(c['rounds'] for c in tests.values())
    order = list(enumerate(tests))
    for r in range(count + 1):
        for i, key in (order if r % 2 else reversed(order)):
            case = tests[key]
            if r > case['rounds']:
                continue
            modes = case['modes']
            first = (r - 1 + i) % len(modes)
            for pos, mode in enumerate(modes[first:] + modes[:first]):
                item = sample(case, mode, info, big)
                if r:
                    result['samples'].append(dict(test=key, mode=mode, round=r, position=pos, **item))
        save()
        print(f'round {r}/{count}, {len(result["samples"])} samples', flush=True)
    result['complete'] = True
    save()
    print(out)


if __name__ == '__main__':
    main()
