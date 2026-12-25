"""Measure build-time stream specializations with paired HTTP and binary loads."""
import argparse
import csv
import json
from pathlib import Path
import platform
import resource
from statistics import median
import subprocess as sp
import sys

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / 'todo'))
import async_runtime as stages
import socket_bench as pairs

DEFAULT = pairs.ROOT / 'target/r7-run'
# Seven checked messages per cycle in either protocol.
CASES = [('http', 1, 512), ('http', 16, 2048), ('http', 64, 4096),
         ('http', 1024, 24576), ('records', 64, 4096), ('records', 1024, 8192)]
FINAL = [('http', 1024, 131072), ('records', 1024, 32768),
         ('ramp', 1024, sum(work for _, work in stages.RAMP))]
EXTERNAL = ['hyper', 'arm64-server']
TRIALS = [f'r{i}' for i in range(7, 14)] + ['r11index', 'r11send', 'r11general']
DELTAS = ['rps_vs_parent', 'p99_vs_parent', 'rps_vs_r345c', 'p99_vs_r345c',
          'rps_vs_hyper', 'rps_vs_arm64']


def read_flags(out, mode):
    return list(filter(None, (out / (mode + '.flags')).read_text().split(',')))


def build(out, name, flags):
    pairs.OUT = out
    pairs.ENV.update(CARGO_NET_OFFLINE='true', CARGO_BUILD_JOBS='4')
    pairs.ENV['TODO_STREAM_TRIAL'] = ','.join(['control', *flags])
    pairs.ENV['TODO_RUNTIME_STAGE'] = 'r345c'
    server = pairs.build('native', pairs.COMPILER, name)
    check = sp.check_output([server]).decode()
    tests = ['tests::verify_resume_contract', 'streams::weighted_record_matches_the_reference']
    if 'r8' in flags:
        tests.append('streams::typed::typed_pipeline_and_bad_suffix')
    if 'r12' in flags:
        tests.append('streams::typed::sparse_and_dense_replies_match_the_original_store')
    for test in tests:
        if test + ' ... ok' not in check:
            raise RuntimeError(check)
    sp.run([server, '--ignored', '--exact', 'tests::native_1024_socket_pairs'], check=True)
    (out / (name + '.flags')).write_text(','.join(flags))


def modes(data, protocol):
    native = list(dict.fromkeys(['r345c', *data.get('also', []), data['parent'], data['candidate']]))
    return native if protocol == 'records' else native + EXTERNAL


def benchmark(args):
    out = args.out
    name = args.stage
    host = out / 'host'
    cases = FINAL if args.final else CASES
    data = dict(candidate=name, parent=args.parent, rounds=args.rounds, final=args.final,
                host=platform.platform(), rust=sp.check_output(['rustc', '-V'], text=True).strip(),
                compiler=pairs.digest(pairs.COMPILER), also=args.also, samples=[])
    executables = {k: out / k for k in modes(data, 'records')}
    data['flags'] = {k: read_flags(out, k) for k in executables}
    executables.update({'hyper': host, 'arm64-server': out / 'arm64'})
    data['executables'] = {k: pairs.digest(p) for k, p in executables.items()}
    assert len(set(data['executables'].values())) == len(executables)
    path = out / (name + ('-final' if args.final else '') + '.json')
    for r in range(args.rounds + 1):
        for protocol, count, cycles in cases if r % 2 else reversed(cases):
            if protocol == 'records':
                pairs.ENV['TODO_PAIR_RECORDS'] = '1'
            else:
                pairs.ENV.pop('TODO_PAIR_RECORDS', None)
            order = modes(data, protocol)
            offset = (r + cases.index((protocol, count, cycles))) % len(order)
            for mode in order[offset:] + order[:offset]:
                variant = mode if mode in EXTERNAL else 'native-puro'
                ramp = stages.RAMP if protocol == 'ramp' else None
                work = cycles if r or ramp else min(cycles, 4096)
                row = pairs.sample(host, executables[mode], variant, count, work, ramp=ramp)
                if r:
                    data['samples'].append(dict(protocol=protocol, connections=count,
                                                mode=mode, round=r, requests=7 * work, **row))
        print(path.name, 'round', r, flush=True)
        if r:
            path.write_text(json.dumps(data, separators=(',', ':')) + '\n')
    return path


def report(path):
    data = json.loads(path.read_text())
    cases = FINAL if data['final'] else CASES
    rounds = data['rounds']
    rows = data['samples']
    assert len(rows) == rounds * sum(len(modes(data, protocol)) for protocol, _, _ in cases)
    print(path.stem, sum(r['requests'] for r in rows), 'checked responses')
    name, base = data['candidate'], data['parent']
    assert name in TRIALS and name != base
    assert set(data['executables']) == set(modes(data, 'http'))
    assert len(set(data['executables'].values())) == len(data['executables'])
    flags = {k: list(filter(None, v)) for k, v in data['flags'].items()}
    assert flags['r345c'] == [] and flags[name] == flags[base] + [name]
    for protocol, count, cycles in cases:
        group = [s for s in rows if s['protocol'] == protocol and s['connections'] == count]
        summary = {}
        for mode in modes(data, protocol):
            runs = [s for s in group if s['mode'] == mode]
            assert [s['round'] for s in runs] == list(range(1, rounds + 1))
            for s in runs:
                assert s['requests'] == 7 * cycles
                assert s['rps'] == round(s['requests'] * 1e9 / s['elapsed_ns'])
                assert 0 < s['p50_us'] <= s['p95_us'] <= s['p99_us']
                if protocol == 'ramp':
                    assert sum(p['elapsed_ns'] for p in s['phases']) == s['elapsed_ns']
                    assert [(p['active'], p['requests']) for p in s['phases']] == [
                        (n, work * 7) for n, work in stages.RAMP]
            metrics = [median(s[k] for s in runs) for k in stages.METRICS]
            summary[mode] = round(metrics[0] / 1000, 1)
            deltas = []
            for ref in (base, 'r345c'):
                for metric in ('rps', 'p99_us'):
                    deltas.extend(stages.paired(group, mode, ref, metric))
            for ref in EXTERNAL:
                deltas.extend([''] * 3 if protocol == 'records'
                              else stages.paired(group, mode, ref, 'rps'))
            yield [path.stem, base, protocol, count, mode, *metrics, *deltas]
        delta = [tuple(round(x, 2) for x in stages.paired(group, name, base, metric))
                 for metric in ('rps', 'p99_us')]
        print(protocol, count, summary, 'vs', base, *delta)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('stage', choices=['controls', 'report', *TRIALS])
    parser.add_argument('--parent', choices=['r345c', *TRIALS], default='r345c')
    parser.add_argument('--out', type=Path, default=DEFAULT)
    parser.add_argument('--rounds', type=int, default=10)
    parser.add_argument('--final', action='store_true')
    parser.add_argument('--also', choices=TRIALS, action='append', default=[],
                        help='additional built native control')
    parser.add_argument('--csv', type=Path)
    args = parser.parse_args()
    args.out = args.out.resolve()
    if not __debug__ or args.rounds < 1:
        parser.error('Enable assertions and select positive rounds')
    if args.stage == 'report':
        paths = sorted(args.out.glob('r[0-9]*.json'))
        if not paths or not args.csv:
            parser.error('Expected JSON samples and --csv')
        with args.csv.open('w', newline='') as stream:
            writer = csv.writer(stream, lineterminator='\n')
            writer.writerow(['trial', 'parent', 'protocol', 'streams', 'mode', *stages.METRICS,
                             *[k + x for k in DELTAS for x in ('_pct', '_low', '_high')]])
            for path in paths:
                for row in report(path):
                    writer.writerow([round(v, 5) if isinstance(v,float) else v for v in row])
        return
    if platform.system() != 'Darwin' or platform.machine() != 'arm64':
        parser.error('Standalone assembly requires Darwin arm64')
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    if 0 <= soft < 2300:
        resource.setrlimit(resource.RLIMIT_NOFILE, (2300, hard))
    args.out.mkdir(exist_ok=True, parents=True)
    if args.stage == 'controls':
        stages.build('controls', args.out)
        build(args.out, 'r345c', [])
        return
    if args.stage == args.parent:
        parser.error('A stage cannot be its own parent')
    if args.final:
        # Relink all final variants against one revision. Preserve short samples.
        for mode in dict.fromkeys(['r345c', *args.also, args.parent, args.stage]):
            flags = read_flags(args.out, mode)
            build(args.out, mode, flags)
    else:
        flags = read_flags(args.out, args.parent)
        build(args.out, args.stage, [*flags, args.stage])
    list(report(benchmark(args)))


if __name__ == '__main__':
    main()
