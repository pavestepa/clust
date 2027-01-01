"""Measure F3 with frozen controls and a same-runtime F1/F2/F3 repeat."""
import csv
import json
from pathlib import Path
import platform
from statistics import median
import subprocess as sp

from service_bench import MODES, TESTS, controls, handler, inputs, order, pairs, runtime, save
from selection_probe import ARCHIVE, OUT, WORK, limit

HTTP = ['f3', 'f2', 'f1', 'a3-puro', 'coli', 'hyper', 'arm64', 'hyper-arm64', 'manual-r12']
RECORDS = ['records-f3', 'records-f2', 'records-f1', 'queued', 'manual-r12']
REPEAT = ['crud-long', 'get-long', 'records']
METRICS = [*runtime.METRICS, 'server_user_ms', 'server_kernel_ms']


def schedule(case, matched):
    if matched:
        prefix = 'records-' if case == 'records' else ''
        return 18, [prefix+stage for stage in ['f3', 'f2-current', 'f1-current']]
    return (20, RECORDS) if case == 'records' else (18, HTTP)


def build():
    pairs.OUT = WORK/'servers'
    pairs.OUT.mkdir(parents=True, exist_ok=True)
    pairs.ENV.update(CARGO_NET_OFFLINE='true', CARGO_BUILD_JOBS='4')
    paths = controls()
    ref = json.loads((ARCHIVE/'f2-http.json').read_text())
    for name, old in [('f1', 'f1-service/candidate'), ('records-f1', 'f1-service/records'),
                      ('queued', 'f1-service/queued'), ('f2', 'f2-service/f2'),
                      ('records-f2', 'f2-service/records-f2')]:
        paths[name] = OUT/old
    for name, path in paths.items():
        assert pairs.digest(path) == ref['binaries'][name], name
    evidence = {}
    for binary in (False, True):
        if binary:
            pairs.ENV['TODO_PAIR_RECORDS'] = '1'
        prefix = 'records-' if binary else ''
        for stage in ['f1', 'f2', 'f3']:
            name = prefix+stage+('' if stage == 'f3' else '-current')
            pairs.ENV['CLUST_SEMANTIC'] = stage
            exe = pairs.build('native', pairs.COMPILER, name)
            paths[name] = exe
            src, = (pairs.OUT/'pairs/release/build').rglob('out/nativePuro.cl')
            assert pairs.digest(src) == ref['evidence'][prefix+'f2']['source']
            ir = src.with_suffix('.ll')
            key, plans = handler(pairs.COMPILER, src, stage)
            assert pairs.digest(ir) == key
            code = ir.read_text()
            offers = [s for s in code.splitlines() if s.startswith('; clust.buffers.')]
            direct = stage != 'f1'
            assert len(offers) == (2+int(binary) if direct else 0)
            assert 'borrowed_response' not in code
            if stage == 'f3':
                assert all('clust.buffers.v2' in s for s in offers)
                assert any(s.startswith('ARCO F3 ') for s in plans)
            test = sp.check_output([exe], env=pairs.ENV, text=True)
            checks = ['typed_pipeline_and_bad_suffix', 'sparse_and_dense_replies_match_the_original_store',
                      'verify_resume_contract']
            if direct:
                checks.extend(['bounded_sinks_keep_the_payload_and_retry_short_buffers',
                               'direct_bounds_and_input_length_are_checked_before_publication'])
            if binary:
                checks.append('weighted_record_matches_the_reference')
                if direct:
                    checks.append('record_selection_preserves_the_value_on_both_sides_of_the_cutoff')
            assert all(t+' ... ok' in test for t in checks)
            limits = (src.parent/'record_limits.rs').read_text() if direct and binary else None
            obj = pairs.digest(src.with_suffix('.o'))
            if stage == 'f3':
                assert obj == evidence[prefix+'f2-current']['object']
                assert not binary or limits == '(384, 0)'
            evidence[name] = dict(source=pairs.digest(src), ir=key, offers=offers, object=obj,
                                  limits=limits, plans=plans,
                                  tests=[s.split()[1] for s in test.splitlines() if s.endswith(' ... ok')])
    pairs.ENV.pop('CLUST_SEMANTIC')
    pairs.ENV.pop('TODO_PAIR_RECORDS')
    sources = inputs()
    for name in ['compiler/service_plan.rs', 'compiler/src/semantic/arco.cl', 'runtime/service/src/lib.rs',
                 'performance/specializations/records.cl', 'performance/todo/service_bench.py',
                 'performance/todo/semantic_bench.py']:
        sources[name] = pairs.digest(pairs.ROOT/name)
    data = dict(stage='f3', compiler=pairs.digest(pairs.COMPILER), script=pairs.digest(Path(__file__)),
                host=platform.platform(), sources=sources, evidence=evidence,
                binaries={name:pairs.digest(v) for name,v in paths.items()})
    save(WORK/'build.json', data)
    return data, paths


def collect(data, paths, matched):
    cases = REPEAT if matched else list(TESTS)
    dest = WORK/('paired.json' if matched else 'http.json')
    data = dict(data, samples=[], matched=matched)
    rounds = max(schedule(c, matched)[0] for c in cases)
    for r in range(rounds+1):
        for case in order(r, len(cases), cases):
            n, modes = schedule(case, matched)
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
    matched, rows = data['matched'], data['samples']
    assert data['complete'] and len(rows) == (162 if matched else 1234)
    with path.with_suffix('.csv').open('w', newline='') as f:
        writer = csv.writer(f, lineterminator='\n')
        writer.writerow(['case', 'connections', 'requests_per_sample', 'rounds', 'mode', *METRICS,
                         'f3_rps_pct', 'low95', 'high95', 'f3_p99_pct', 'p99_low95', 'p99_high95'])
        for case in (REPEAT if matched else TESTS):
            connections, cycles = TESTS[case]
            group = [s for s in rows if s['case'] == case]
            n, modes = schedule(case, matched)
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
    limit()
    info, exes = build()
    collect(info, exes, True)
    collect(info, exes, False)
