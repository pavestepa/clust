"""Measure an inferred owner against the frozen checked services and manual R12."""
import argparse
import csv
import json
from pathlib import Path
import platform
import resource
from statistics import median
import subprocess as sp

from semantic_bench import CASES, OUT as PRIOR, handler, inputs, order, pairs, runtime, save

OUT = pairs.ROOT / 'target/service'
ARCHIVE = pairs.HERE.parent / 'results/2026-12-27/todo'
HTTP = ['candidate', 'a3-puro', 'coli', 'hyper', 'arm64', 'hyper-arm64', 'manual-r12']
RECORDS = ['records', 'queued', 'manual-r12']
MODES = {'coli': 'native-coli', 'hyper': 'hyper', 'arm64': 'arm64-server', 'hyper-arm64': 'arm64'}
TESTS = {**CASES, 'records': (1024, 32768)}


def controls():
    ref = json.loads((ARCHIVE / 'http.json').read_text())['build']
    manual = json.loads((ARCHIVE / 'r12.json').read_text())['handlers']
    assert ref['binaries']['puro'] == ref['binaries']['a3']
    assert manual['a3']['binary'] == manual['puro']['binary']
    for name, key in ref['binaries'].items():
        assert pairs.digest(PRIOR / name) == key
    assert pairs.digest(PRIOR / 'r12/a3') == manual['a3']['binary']
    assert pairs.digest(OUT / 'frozen-a3') == ref['compiler']
    return {'a3-puro': PRIOR / 'a3', 'coli': PRIOR / 'puro', 'hyper': PRIOR / 'host',
            'arm64': PRIOR / 'arm64', 'hyper-arm64': PRIOR / 'host',
            'manual-r12': PRIOR / 'r12/a3'}


def build(stage, compiler):
    out = OUT / (stage + '-service')
    out.mkdir(exist_ok=True, parents=True)
    pairs.OUT = out
    pairs.ENV.update(CARGO_NET_OFFLINE='true', CARGO_BUILD_JOBS='4')
    executables = controls()
    tests = {}
    evidence = {}
    # Only the binary reference needs the old "control" switch. Neither
    # candidate sets a trial flag or includes the borrowed response template.
    pairs.ENV['TODO_STREAM_TRIAL'] = 'control'
    executables['queued'] = pairs.build('native', OUT / 'frozen-a3', 'queued')
    pairs.ENV.pop('TODO_STREAM_TRIAL')
    pairs.ENV['CLUST_SEMANTIC'] = stage
    for name in ('candidate', 'records'):
        if name == 'records':
            pairs.ENV['TODO_PAIR_RECORDS'] = '1'
        exe = pairs.build('native', compiler, name)
        executables[name] = exe
        src, = (out / 'pairs/release/build').rglob('out/nativePuro.cl')
        key, plans = handler(compiler, src, stage)
        ir = src.with_suffix('.ll')
        assert key == pairs.digest(ir)
        offers = [s for s in ir.read_text().splitlines() if s.startswith('; clust.service.')]
        assert not any('borrowed_response' in line for line in offers)
        assert any('@native_puro_http(' in line for line in offers)
        if name == 'records':
            assert any('@copied_record(' in line for line in offers)
        else:
            assert pairs.digest(src) == json.loads((ARCHIVE/'http.json').read_text())['build']['handlers']['a3']['source']
        result = sp.check_output([exe], env=pairs.ENV, text=True)
        assert 'typed_pipeline_and_bad_suffix ... ok' in result
        assert 'verify_resume_contract ... ok' in result
        if name == 'records':
            assert 'weighted_record_matches_the_reference ... ok' in result
        if stage == 'f1':
            assert 'sparse_and_dense_replies_match_the_original_store ... ok' in result
        tests[name] = [s.split()[1] for s in result.splitlines() if s.endswith(' ... ok')]
        evidence[name] = dict(source=pairs.digest(src), ir=key, offers=offers, plans=plans,
                              obj=pairs.digest(src.with_suffix('.o')))
    pairs.ENV.pop('CLUST_SEMANTIC')
    pairs.ENV.pop('TODO_PAIR_RECORDS')
    sources = inputs()
    for path in [pairs.ROOT/'compiler/service_plan.rs', pairs.HERE/'semantic_bench.py',
                 pairs.HERE.parent/'specializations/records.cl']:
        sources[str(path.relative_to(pairs.ROOT))] = pairs.digest(path)
    data = dict(stage=stage, compiler=pairs.digest(compiler), script=pairs.digest(Path(__file__)),
                host=platform.platform(), sources=sources, tests=tests, evidence=evidence,
                binaries={name: pairs.digest(p) for name, p in executables.items()},
                samples=[], complete=False)
    save(OUT / (stage + '-build.json'), data)
    return data, executables


def measure(stage, compiler):
    data, exes = build(stage, compiler)
    path = OUT / (stage + '-http.json')
    for r in range(15):
        for case in order(r, len(TESTS), TESTS):
            connections, cycles = TESTS[case]
            pairs.ENV.pop('TODO_PAIR_READS', None)
            pairs.ENV.pop('TODO_PAIR_RECORDS', None)
            modes = HTTP
            if case == 'records':
                if r > 12:
                    continue
                pairs.ENV['TODO_PAIR_RECORDS'] = '1'
                modes = RECORDS
            elif case == 'get-long':
                pairs.ENV['TODO_PAIR_READS'] = '1'
            start = max(r - 1, 0) + list(TESTS).index(case)
            for pos, name in enumerate(order(start, len(modes), modes)):
                stats = pairs.sample(exes['hyper'], exes[name], MODES.get(name, 'native-puro'),
                                     connections, cycles if r else min(4096, cycles))
                if r:
                    data['samples'].append(dict(case=case, mode=name, round=r, position=pos,
                                                requests=cycles * 7, **stats))
            if case == 'crud-long':
                print(stage, r, case, [s['rps'] for s in data['samples']
                                       if s['case'] == case and s['round'] == r], flush=True)
        data['complete'] = r == 14
        save(path, data)
    summarize(path)


def summarize(path):
    data = json.loads(path.read_text())
    rows = data['samples']
    assert data['complete'] and len(rows) == len(CASES) * 14 * len(HTTP) + 12 * len(RECORDS)
    with path.with_suffix('.csv').open('w', newline='') as f:
        writer = csv.writer(f, lineterminator='\n')
        writer.writerow(['case', 'connections', 'requests_per_sample', 'rounds', 'mode',
                         *runtime.METRICS, 'candidate_rps_pct', 'low95', 'high95',
                         'candidate_p99_pct', 'p99_low95', 'p99_high95'])
        for case, (connections, cycles) in TESTS.items():
            modes, rounds = (RECORDS, 12) if case == 'records' else (HTTP, 14)
            group = [s for s in rows if s['case'] == case]
            for name in modes:
                samples = [s for s in group if s['mode'] == name]
                assert [s['round'] for s in samples] == list(range(1, rounds + 1))
                assert sorted(s['position'] for s in samples) == sorted(
                    list(range(len(modes))) * (rounds // len(modes)))
                for s in samples:
                    assert s['requests'] == 7 * cycles
                    assert s['rps'] == round(s['requests'] * 1e9 / s['elapsed_ns'])
                    assert 0 < s['p50_us'] <= s['p95_us'] <= s['p99_us']
                    assert s['server_cpu_ms'] > 0 and s['peak_rss_bytes'] > 0
                values = [round(median(s[m] for s in samples), 4) for m in runtime.METRICS]
                delta = [round(v, 4) for metric in ('rps', 'p99_us')
                         for v in runtime.paired(group, modes[0], name, metric)]
                writer.writerow([case, connections, 7 * cycles, rounds, name, *values, *delta])
    print(path.stem, len(rows), 'samples', sum(s['requests'] for s in rows), 'checked responses')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('stage', choices=['f0', 'f1'])
    parser.add_argument('--compiler', type=Path, default=pairs.COMPILER)
    args = parser.parse_args()
    if not __debug__ or platform.system() != 'Darwin' or platform.machine() != 'arm64':
        parser.error('Use Darwin arm64 and enable assertions')
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    if soft < 4096:
        resource.setrlimit(resource.RLIMIT_NOFILE, (4096, hard))
    measure(args.stage, args.compiler.resolve())
