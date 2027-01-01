"""Replay each A4-A6 selector with the original checked Todo and framed controls."""
import argparse
import csv
import json
from pathlib import Path
import platform
from statistics import median
import subprocess as sp

from service_bench import MODES, TESTS, controls, handler, inputs, order, pairs, runtime, save
from selection_bench import HTTP, RECORDS, METRICS
from selection_probe import WORK as F3, OUT, limit

WORK = OUT/'advance'
ARCHIVE = pairs.HERE.parent/'results/2026-12-27/selection'
STAGES = ['a4', 'a5', 'a6']


def schedule(case, stage):
    if case == 'records':
        return 24, ['records-'+stage, *RECORDS]
    return 20, [stage, *HTTP]


def build(compiler, stage):
    pairs.OUT = WORK/'servers'
    pairs.OUT.mkdir(parents=True, exist_ok=True)
    pairs.ENV.update(CARGO_NET_OFFLINE='true', CARGO_BUILD_JOBS='4')
    paths = controls()
    ref = json.loads((ARCHIVE/'http.json').read_text())
    for name, old in [('f1', 'f1-service/candidate'), ('records-f1', 'f1-service/records'),
                      ('queued', 'f1-service/queued'), ('f2', 'f2-service/f2'),
                      ('records-f2', 'f2-service/records-f2')]:
        paths[name] = OUT/old
    for name in ['f3', 'records-f3']:
        paths[name] = F3/'servers'/name
    for name, path in paths.items():
        assert pairs.digest(path) == ref['binaries'][name], name
    evidence = {}
    for binary in (False, True):
        if binary:
            pairs.ENV['TODO_PAIR_RECORDS'] = '1'
        prefix = 'records-' if binary else ''
        name = prefix+stage
        pairs.ENV['CLUST_SEMANTIC'] = stage
        exe = pairs.build('native', compiler, name)
        paths[name] = exe
        src, = (pairs.OUT/'pairs/release/build').rglob('out/nativePuro.cl')
        control = ref['evidence'][prefix+'f3']
        assert pairs.digest(src) == control['source']
        ir = src.with_suffix('.ll')
        key, plans = handler(compiler, src, stage)
        assert pairs.digest(ir) == key
        old, _ = handler(compiler, src, 'f3')
        code = ir.read_text()
        offers = [s for s in code.splitlines() if s.startswith('; clust.buffers.')]
        assert offers == control['offers'] and 'borrowed_response' not in code
        assert any(s.startswith('ARCO F3 ') for s in plans)
        test = sp.check_output([exe], env=pairs.ENV, text=True)
        checks = [s.split()[1] for s in test.splitlines() if s.endswith(' ... ok')]
        assert sorted(checks) == sorted(control['tests'])
        limits = (src.parent/'record_limits.rs').read_text() if binary else None
        assert limits == control['limits']
        obj = pairs.digest(src.with_suffix('.o'))
        evidence[name] = dict(source=pairs.digest(src), ir=key, offers=offers, object=obj,
                              limits=limits, plans=plans, tests=checks, f3_ir=old,
                              same_ir=old==key, same_object=obj==control['object'])
        print(name, 'same IR', key == old, 'same object', obj == control['object'], flush=True)
    pairs.ENV.pop('CLUST_SEMANTIC')
    pairs.ENV.pop('TODO_PAIR_RECORDS')
    sources = inputs()
    for name in ['compiler/service_plan.rs', 'runtime/service/src/lib.rs',
                 'performance/specializations/records.cl', 'performance/todo/service_bench.py',
                 'performance/todo/semantic_bench.py']:
        sources[name] = pairs.digest(pairs.ROOT/name)
    for name, sha in sources.items():
        assert ref['sources'][name] == sha, name
    data = dict(stage=stage, compiler=pairs.digest(compiler), script=pairs.digest(Path(__file__)),
                host=platform.platform(), sources=sources, evidence=evidence,
                binaries={name:pairs.digest(v) for name,v in paths.items()})
    return data, paths


def collect(data, paths):
    stage = data['stage']
    cases = list(TESTS)
    dest = WORK/(stage+'-http.json')
    data = dict(data, samples=[])
    rounds = max(schedule(c, stage)[0] for c in cases)
    for r in range(rounds+1):
        for case in order(r, len(cases), cases):
            n, modes = schedule(case, stage)
            if r > n:
                continue
            connections, cycles = TESTS[case]
            pairs.ENV.pop('TODO_PAIR_READS', None)
            pairs.ENV.pop('TODO_PAIR_RECORDS', None)
            if case == 'records':
                pairs.ENV['TODO_PAIR_RECORDS'] = '1'
            elif case == 'get-long':
                pairs.ENV['TODO_PAIR_READS'] = '1'
            start = max(r-1, 0) + cases.index(case)
            for pos, name in enumerate(order(start, len(modes), modes)):
                stats = pairs.sample(paths['hyper'], paths[name], MODES.get(name, 'native-puro'),
                                     connections, cycles if r else min(4096, cycles), split_cpu=True)
                if r:
                    data['samples'].append(dict(mode=name, case=case, round=r, position=pos,
                                                requests=cycles*7, **stats))
        data['complete'] = r == rounds
        save(dest, data)
        print(dest.stem, r, len(data['samples']), flush=True)
    summarize(dest)


def summarize(path):
    data = json.loads(path.read_text())
    stage, rows = data['stage'], data['samples']
    assert data['complete'] and len(rows) == 1544
    with path.with_suffix('.csv').open('w', newline='') as f:
        writer = csv.writer(f, lineterminator='\n')
        writer.writerow(['case', 'connections', 'requests_per_sample', 'rounds', 'mode', *METRICS,
                         'gain_pct', 'low95', 'high95', 'p99_pct', 'p99_low95', 'p99_high95'])
        for case in TESTS:
            connections, cycles = TESTS[case]
            group = [s for s in rows if s['case'] == case]
            n, modes = schedule(case, stage)
            for name in modes:
                samples = [s for s in group if s['mode'] == name]
                assert [s['round'] for s in samples] == list(range(1, n+1))
                assert sorted(s['position'] for s in samples) == sorted(list(range(len(modes)))*(n//len(modes)))
                for s in samples:
                    assert s['requests'] == cycles*7 and s['rps'] == round(cycles*7*1e9/s['elapsed_ns'])
                    assert 0 < s['p50_us'] <= s['p95_us'] <= s['p99_us']
                    assert s['server_cpu_ms'] > 0 and s['peak_rss_bytes'] > 0
                values = [round(median(s[m] for s in samples), 4) for m in METRICS]
                delta = [round(v, 4) for m in ('rps', 'p99_us')
                         for v in runtime.paired(group, modes[0], name, m)]
                writer.writerow([case, connections, cycles*7, n, name, *values, *delta])
    print(path.stem, len(rows), 'samples', sum(s['requests'] for s in rows), 'verified replies', flush=True)


if __name__ == '__main__':
    if not __debug__ or platform.system() != 'Darwin' or platform.machine() != 'arm64':
        raise RuntimeError('Use Darwin arm64 and enable assertions')
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('stage', choices=STAGES)
    parser.add_argument('--compiler', type=Path, default=pairs.COMPILER)
    args = parser.parse_args()
    limit()
    collect(*build(args.compiler.resolve(), args.stage))
