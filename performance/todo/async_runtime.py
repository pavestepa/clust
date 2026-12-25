"""Rotate frozen Clust stages against Hyper and a standalone Darwin ARM64 server."""
import argparse
import csv
import json
import platform
import random
import resource
import subprocess as sp
from pathlib import Path
from statistics import median

import socket_bench as pairs

OUT = pairs.ROOT / 'target/async-puro'
STAGES = ['r0', 'r1', 'r2', 'r2b']
# Combined trials retain both R2 and R34 in the same rotating round.
COMBINATIONS = {'r345': 'r5adaptive', 'r345b': 'r345', 'r345c': 'r345b'}
TRIALS = {'r3', 'r4', 'r5', 'r5wake', 'r34', 'r5adaptive', *COMBINATIONS}
SWEEP = [(1, 1024), (16, 2048), (64, 4096), (1024, 16384)]
LONG = [(1024, 131072)]
RAMP = [(16, 2048), (64, 4096), (1024, 16384), (64, 4096), (16, 2048)]
RAMP_CASE = [(max(n for n, _ in RAMP), sum(work for _, work in RAMP))]


def build(stage, output_dir):
    pairs.OUT = output_dir
    pairs.ENV.update(CARGO_NET_OFFLINE='true', CARGO_BUILD_JOBS='4')
    if stage == 'controls':
        if platform.system() == 'Darwin':
            sp.run(['clang', '-arch', 'arm64', pairs.HERE / 'async_pg/server.s',
                    '-o', output_dir / 'arm64'], check=True)
        pairs.ENV.pop('TODO_RUNTIME_STAGE', None)
        pairs.build('host', pairs.COMPILER, 'host')
    else:
        pairs.ENV['TODO_RUNTIME_STAGE'] = stage
        server = pairs.build('native', pairs.COMPILER, stage)
        if stage in ('r3', 'r4', 'r34', 'r345', 'r345b', 'r345c'):
            # A missing compiler proof must not silently benchmark fallback.
            check = sp.check_output([server, '--exact', 'tests::verify_resume_contract'])
            if b'1 passed' not in check:
                raise RuntimeError('Missing resume contract test')


def modes_for(stage):
    if stage in COMBINATIONS:
        native = ['r2', 'r34', COMBINATIONS[stage], stage]
    else:
        native = ['r2', stage] if stage in TRIALS else STAGES[:STAGES.index(stage) + 1]
    return native + ['hyper', 'arm64-server']


def measure(stage, rounds, long_run, output_dir, ramp=False):
    # Revisit all preceding stages in each round to control for machine drift.
    modes = modes_for(stage)
    host = output_dir / 'host'
    executables = {key: output_dir / key for key in modes[:-2]}
    executables.update({'hyper': host, 'arm64-server': output_dir / 'arm64'})
    cases = RAMP_CASE if ramp else LONG if long_run else SWEEP
    report = dict(stage=stage, platform=platform.platform(), rounds=rounds,
                  rust=sp.check_output(['rustc', '-V'], text=True).strip(),
                  compiler=pairs.digest(pairs.COMPILER),
                  executables={k: pairs.digest(p) for k, p in executables.items()},
                  samples=[])
    if len(set(report['executables'].values())) != len(modes):
        raise ValueError('Expected separate executables for every stage')
    suffix = '-ramp' if ramp else '-long' if long_run else ''
    output = output_dir / (stage + suffix + '.json')
    for r in range(rounds + 1):
        split = r % len(cases)
        order = cases[split:] + cases[:split]
        for count, cycles in (order if r % 2 == 0 else order[::-1]):
            start = (r + cases.index((count, cycles))) % len(modes)
            for key in modes[start:] + modes[:start]:
                mode = 'native-puro' if key in modes[:-2] else key
                stats = pairs.sample(host, executables[key], mode, count,
                                     cycles if r or ramp else min(8192, cycles),
                                     ramp=RAMP if ramp else None)
                if r:
                    report['samples'].append(dict(round=r, mode=key, connections=count,
                                                  requests=7 * cycles, **stats))
        if r:
            output.write_text(json.dumps(report, indent=1) + '\n')
            print(stage, 'round', r, flush=True)
    for count, _ in cases:
        for key in modes:
            rows = [s for s in report['samples'] if s['connections'] == count and s['mode'] == key]
            print(count, key, *(median(s[k] for s in rows) for k in ('rps', 'p99_us', 'peak_rss_bytes')))


def paired(rows, candidate, reference, metric):
    def values(mode):
        return {s['round']: s[metric] for s in rows if s['mode'] == mode}
    after, before = values(candidate), values(reference)
    assert after.keys() == before.keys()
    ratios = [after[i] / before[i] for i in sorted(after)]
    # Match the paired median interval in performance/puro-global/compare.py.
    rng = random.Random(14791)
    boot = sorted(median(rng.choices(ratios, k=len(ratios))) for _ in range(5000))
    return tuple((v - 1) * 100 for v in (median(ratios), boot[124], boot[4874]))


METRICS = ('rps', 'p50_us', 'p95_us', 'p99_us', 'server_cpu_ms', 'peak_rss_bytes')


def report(path):
    summary = []
    data = json.loads(path.read_text())
    modes = list(data['executables'])
    rounds = data['rounds']
    ramp = path.stem.endswith('-ramp')
    cases = RAMP_CASE if ramp else LONG if path.stem.endswith('-long') else SWEEP
    if 'owners' in data:
        stage = 'r4'
        cases = [(count, cycles) for count, cycles in cases if count % data['owners'] == 0]
        expected = modes_for(stage)
        if data['backend'] != 'kqueue' or data['database'] != 'memory':
            expected.pop()
        assert modes == expected
    else:
        stage = data['stage']
        assert modes == modes_for(stage)
    assert len(data['samples']) == len(cases) * len(modes) * rounds
    assert len(set(data['executables'].values())) == len(modes)
    print(path.name, sum(s['requests'] for s in data['samples']), 'verified requests')
    for count, cycles in cases:
        rows = [s for s in data['samples'] if s['connections'] == count]
        for mode in modes:
            runs = [s for s in rows if s['mode'] == mode]
            assert [s['round'] for s in runs] == list(range(1, rounds + 1))
            for s in runs:
                assert s['requests'] == 7 * cycles
                assert round(s['requests'] * 1e9 / s['elapsed_ns']) == s['rps']
                assert 0 < s['p50_us'] <= s['p95_us'] <= s['p99_us']
                if ramp:
                    assert [(p['active'], p['requests']) for p in s['phases']] == [
                        (n, work * 7) for n, work in RAMP]
                    assert sum(p['elapsed_ns'] for p in s['phases']) == s['elapsed_ns']
                    for p in s['phases']:
                        assert p['rps'] == round(p['requests'] * 1e9 / p['elapsed_ns'])
                        assert 0 < p['p50_us'] <= p['p95_us'] <= p['p99_us']
            values = [round(median(s[k] for s in runs), 4) for k in METRICS]
            summary.append([path.stem, count, mode, *values])
            print(count, mode, *values)
            if ramp:
                for index, (active, _) in enumerate(RAMP):
                    levels = [round(median(s['phases'][index][k] for s in runs), 4)
                              for k in ('rps', 'p50_us', 'p95_us', 'p99_us')]
                    # CPU and peak RSS are observable for the whole process only.
                    summary.append([f'{path.stem}-phase-{index+1}', active, mode, *levels, '', ''])
        controls = modes[modes.index('hyper'):]
        native = modes[:modes.index('hyper')]
        if stage in COMBINATIONS:
            comparisons = [(mode, 'r2') for mode in native[1:]]
            comparisons.extend((stage, mode) for mode in native[1:-1])
        else:
            comparisons = zip(native[1:], native)
        for candidate, reference in comparisons:
            print(count, candidate, 'vs', reference, *(paired(rows, candidate, reference, key)
                                                       for key in ('rps', 'p99_us')))
        for control in controls:
            print(count, stage, 'vs', control, paired(rows, stage, control, 'rps'))
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('stage', choices=['controls', 'report'] + STAGES + sorted(TRIALS))
    parser.add_argument('--output-dir', type=Path, default=OUT)
    parser.add_argument('--csv', type=Path, help='Write median metrics in report mode')
    parser.add_argument('--build', action='store_true', help='Freeze a new executable')
    parser.add_argument('--rounds', type=int, default=12)
    loads = parser.add_mutually_exclusive_group()
    loads.add_argument('--ramp', action='store_true', help='Change active clients on live streams')
    loads.add_argument('--long', action='store_true', help='896 requests per connection')
    args = parser.parse_args()
    if not __debug__:
        parser.error('Enable assertions')
    if args.stage == 'report':
        reports = sorted([*args.output_dir.glob('r*.json'), *args.output_dir.glob('owners-*.json')])
        if not reports:
            parser.error('No stage reports found')
        summaries = [row for path in reports for row in report(path)]
        if args.csv:
            with args.csv.open('w', newline='') as stream:
                writer = csv.writer(stream, lineterminator='\n')
                writer.writerow(['trial', 'connections', 'mode', *METRICS])
                writer.writerows(summaries)
        return
    if platform.system() != 'Darwin' or platform.machine() != 'arm64':
        parser.error('Use native Darwin ARM64 and enable assertions')
    if args.rounds < 1:
        parser.error('Expected at least one measured round')
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    if 0 <= soft < 2300:
        resource.setrlimit(resource.RLIMIT_NOFILE, (2300, hard))
    folder = args.output_dir.resolve()
    folder.mkdir(exist_ok=True, parents=True)
    if args.build or args.stage == 'controls':
        build(args.stage, folder)
    else:
        measure(args.stage, args.rounds, args.long, folder, args.ramp)


if __name__ == '__main__':
    main()
