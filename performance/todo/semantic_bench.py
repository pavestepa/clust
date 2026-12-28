"""Measure checked Todo HTTP handlers under the same runtime and verified client."""
import argparse
import csv
import hashlib
import json
from pathlib import Path
import platform
import resource
import shutil
import subprocess as sp
from statistics import median

import async_runtime as runtime
import socket_bench as pairs

OUT = pairs.ROOT / 'target/todo-architecture'
FROZEN = pairs.ROOT / 'target/semantic/baseline'
SOURCE = pairs.HERE / 'async_pg'
MODES = {
    'a3': ('a3', 'native-puro'),
    'puro': ('puro', 'native-puro'),
    'coli': ('puro', 'native-coli'),
    'hyper': ('host', 'hyper'),
    'arm64': ('arm64', 'arm64-server'),
    'hyper-arm64': ('host', 'arm64'),
}


def save(path, data):
    tmp = path.with_suffix('.partial')
    tmp.write_text(json.dumps(data, indent=1) + '\n')
    tmp.replace(path)


def handler(compiler, source, selector, optimize=True):
    env = dict(pairs.ENV, CLUST_RUSTC='/missing', CLUST_CARGO='/missing',
               CLUST_PURO='optimize' if optimize else 'off', CLUST_PURO_EXPLAIN='1')
    env.pop('CLUST_SEMANTIC', None)
    if selector:
        env['CLUST_SEMANTIC'] = selector
    cmd = [compiler, 'emit-llvm', source, '--release', '--overflow-checks=on']
    p = sp.run(cmd, check=True, env=env, cwd=SOURCE, capture_output=True)
    report = p.stderr.decode()
    if 'emission fallback' in report or 'PURO rejected physical' in report:
        raise RuntimeError(report[-2000:])
    return hashlib.sha256(p.stdout).hexdigest(), [
        s for s in report.splitlines() if s.startswith(('SEM ', 'LIRA ', 'SEAL ', 'ARCO '))
    ]


def inputs():
    files = [SOURCE / n for n in ('build.rs', 'Cargo.toml', 'Cargo.lock', 'codec.cl',
                                  'http.cl', 'server.s', 'codec.s')]
    files += sorted((SOURCE / 'src').rglob('*.rs'))
    files += sorted((pairs.ROOT / 'runtime/src').rglob('*.rs'))
    files += [pairs.HERE / name for name in ('bench.py', 'socket_bench.py', 'async_runtime.py')]
    return {str(p.relative_to(pairs.ROOT)): pairs.digest(p) for p in files}


def build():
    OUT.mkdir(exist_ok=True, parents=True)
    pairs.OUT = OUT
    pairs.ENV.update(CARGO_NET_OFFLINE='true', CARGO_BUILD_JOBS='4')
    archive = pairs.HERE.parent / 'results/2026-12-27/architecture/a3.json'
    expected = json.loads(archive.read_text())['build']['compiler']
    previous = FROZEN if FROZEN.exists() else pairs.COMPILER
    if previous == FROZEN and pairs.digest(previous) != expected:
        raise ValueError('Frozen PURO compiler does not match the five-workload control')
    info = dict(pairs.metadata(previous), frozen=previous == FROZEN, sources=inputs(),
                handlers={}, runtime='r345c', tests={})
    runtime.build('controls', OUT)
    pairs.ENV['TODO_RUNTIME_STAGE'] = 'r345c'
    for mode, compiler, selector in [('puro', previous, None), ('a3', pairs.COMPILER, 'a3')]:
        # Cargo tracks TODO_CLUST. Always use distinct paths, including on a replay
        # that uses the current CLI for both selectors.
        path = OUT / (mode + '-compiler')
        shutil.copy2(compiler, path)
        if selector:
            pairs.ENV['CLUST_SEMANTIC'] = selector
        exe = pairs.build('native', path, mode)
        pairs.ENV.pop('CLUST_SEMANTIC', None)
        target, = (OUT / 'pairs/release/build').rglob('out/nativePuro.cl')
        for label in ('nativePuro', 'nativeColi'):
            src = target.with_name(label + '.cl')
            ir = src.with_suffix('.ll')
            key, plans = handler(compiler, src, selector, label == 'nativePuro')
            assert key == pairs.digest(ir)
            record = dict(ir=key, source=pairs.digest(src), object=pairs.digest(src.with_suffix('.o')),
                          plans=plans)
            if label == 'nativePuro':
                current, _ = handler(pairs.COMPILER, src, None)
                v3, _ = handler(pairs.COMPILER, src, 'v3')
                record.update(current_default=current, v3=v3)
                assert current == info['handlers'].get('puro', record)['ir']
                if selector:
                    assert any(s.startswith('LIRA ') for s in plans)
                else:
                    assert not any(s.startswith('LIRA ') for s in plans)
            else:
                assert not any(s.startswith('LIRA ') for s in plans)
            info['handlers'][mode if label == 'nativePuro' else mode + '-coli'] = record
            print(mode, label, key[:12], 'plans', len(plans), flush=True)
        for args in ([], ['--ignored', '--exact', 'tests::native_1024_socket_pairs']):
            result = sp.check_output([exe, *args], env=pairs.ENV, text=True)
            test = 'tests::native_1024_socket_pairs' if args else 'tests::verify_resume_contract'
            assert test + ' ... ok' in result
            info['tests'][mode + '-' + test] = next(s for s in result.splitlines()
                                                    if s.startswith('test result:'))
    assert info['handlers']['puro-coli'] == info['handlers']['a3-coli']
    assert info['handlers']['puro']['source'] == info['handlers']['a3']['source']
    info['binaries'] = {name: pairs.digest(OUT / name) for name in ('puro', 'a3', 'host', 'arm64')}
    print(info['binaries'], flush=True)
    save(OUT / 'build.json', info)


CASES = {**{f'crud-{n}': (n, 1024) for n in (1, 16, 64, 256, 1024)},
         'crud-long': (1024, 131072), 'get-long': (1024, 32768)}
ROUNDS = 12


def verified_build():
    info = json.loads((OUT / 'build.json').read_text())
    assert info['sources'] == inputs() and info['compiler'] == pairs.digest(pairs.COMPILER)
    for name, key in info['binaries'].items():
        assert pairs.digest(OUT / name) == key
    return info


def order(index, width, modes):
    items = list(modes)
    if index // width % 2:
        items.reverse()
    at = index % width
    return items[at:] + items[:at]


def measure():
    info = verified_build()
    report = dict(build=info, script=pairs.digest(Path(__file__)), modes=MODES, cases=CASES,
                  rounds=ROUNDS, samples=[], complete=False)
    for r in range(ROUNDS + 1):
        for case in order(r, len(CASES), CASES):
            connections, cycles = CASES[case]
            if case.startswith('get-'):
                pairs.ENV['TODO_PAIR_READS'] = '1'
            else:
                pairs.ENV.pop('TODO_PAIR_READS', None)
            group = []
            for pos, mode in enumerate(order(max(r - 1, 0) + list(CASES).index(case), len(MODES), MODES)):
                name, variant = MODES[mode]
                work = cycles if r else min(4096, cycles)
                stats = pairs.sample(OUT / 'host', OUT / name, variant, connections, work)
                group.append(f"{mode}={stats['rps']}")
                if r:
                    report['samples'].append(dict(case=case, mode=mode, round=r, position=pos,
                                                  requests=7 * cycles, **stats))
            print(r, case, *group, flush=True)
        if r:
            report['complete'] = r == ROUNDS
            save(OUT / 'http.json', report)
    pairs.ENV.pop('TODO_PAIR_READS', None)


def summarize(path):
    data = json.loads(path.read_text())
    assert data['complete'] and data['rounds'] == ROUNDS
    assert data['cases'] == {n: list(c) for n, c in CASES.items()}
    assert data['modes'] == {n: list(c) for n, c in MODES.items()}
    rows = data['samples']
    assert len(rows) == len(MODES) * len(CASES) * ROUNDS
    out = []
    metrics = ('rps', 'p50_us', 'p95_us', 'p99_us', 'server_cpu_ms', 'peak_rss_bytes')
    for case, (connections, cycles) in CASES.items():
        group = [s for s in rows if s['case'] == case]
        for mode in MODES:
            samples = [s for s in group if s['mode'] == mode]
            assert [s['round'] for s in samples] == list(range(1, ROUNDS + 1))
            assert sorted(s['position'] for s in samples) == sorted(list(range(len(MODES))) * 2)
            for s in samples:
                assert s['requests'] == 7 * cycles
                assert s['rps'] == round(s['requests'] * 1e9 / s['elapsed_ns'])
                assert 0 < s['p50_us'] <= s['p95_us'] <= s['p99_us']
                assert s['peak_rss_bytes'] > 0 and s['server_cpu_ms'] > 0
            values = [round(median(s[m] for s in samples), 4) for m in metrics]
            deltas = [round(p, 4) for m in ('rps', 'p99_us')
                      for p in runtime.paired(group, 'a3', mode, m)]
            out.append([case, connections, 7 * cycles, mode, *values, *deltas])
    with path.with_suffix('.csv').open('w', newline='') as f:
        writer = csv.writer(f, lineterminator='\n')
        writer.writerow(['case', 'connections', 'requests_per_sample', 'mode', *metrics,
                         'a3_rps_pct', 'rps_low95', 'rps_high95',
                         'a3_p99_pct', 'p99_low95', 'p99_high95'])
        writer.writerows(out)
    print(len(rows), 'samples,', sum(r['requests'] for r in rows), 'checked responses')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['build', 'measure', 'report'])
    parser.add_argument('--input', type=Path, default=OUT / 'http.json')
    args = parser.parse_args()
    if not __debug__:
        parser.error('Enable assertions')
    if args.action == 'report':
        summarize(args.input)
    else:
        if platform.system() != 'Darwin' or platform.machine() != 'arm64':
            parser.error('Use Darwin arm64 for the assembly server')
        soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
        if soft < 4096:
            resource.setrlimit(resource.RLIMIT_NOFILE, (4096, hard))
        if args.action == 'build':
            build()
        else:
            measure()
            summarize(OUT / 'http.json')
