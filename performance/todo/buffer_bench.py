"""Measure checked direct byte transfers with the previous executable controls."""
import csv
import json
from pathlib import Path
import platform
import resource
from statistics import median
import subprocess as sp

from service_bench import (OUT, MODES, TESTS, controls, handler, inputs, order, pairs,
                           runtime, save)

ARCHIVE = pairs.HERE.parent / 'results/2026-12-27/services'
HTTP = ['f2', 'f1', 'a3-puro', 'coli', 'hyper', 'arm64', 'hyper-arm64', 'manual-r12']
RECORDS = ['records-f2', 'records-f1', 'queued', 'manual-r12']
ROUNDS = 16


def build(compiler):
    out = OUT/'f2-service'
    out.mkdir(exist_ok=True, parents=True)
    pairs.OUT = out
    pairs.ENV.update(CARGO_NET_OFFLINE='true', CARGO_BUILD_JOBS='4')
    paths = controls()
    ref = json.loads((ARCHIVE/'f1-http.json').read_text())
    for name, old in [('f1','candidate'), ('records-f1','records'), ('queued','queued')]:
        paths[name] = OUT/'f1-service'/old
        assert pairs.digest(paths[name]) == ref['binaries'][old]
    tests, evidence = {}, {}
    for name in ['f1-rebuilt','f2','records-f2']:
        stage = 'f1' if name == 'f1-rebuilt' else 'f2'
        pairs.ENV.update(CLUST_SEMANTIC=stage)
        binary = name == 'records-f2'
        if binary:
            pairs.ENV['TODO_PAIR_RECORDS'] = '1'
        exe = pairs.build('native',compiler,name)
        paths[name] = exe
        src, = (out/'pairs/release/build').rglob('out/nativePuro.cl')
        ir = src.with_suffix('.ll')
        key, plans = handler(compiler,src,stage)
        assert pairs.digest(src) == ref['evidence']['records' if binary else 'candidate']['source']
        assert pairs.digest(ir) == key
        code = ir.read_text()
        offers = [s for s in code.splitlines() if s.startswith('; clust.buffers.v1')]
        assert 'borrowed_response' not in code
        assert len(offers) == (0 if stage == 'f1' else 2+int(binary))
        result = sp.check_output([exe],env=pairs.ENV,text=True)
        for test in ('typed_pipeline_and_bad_suffix','sparse_and_dense_replies_match_the_original_store',
                     'verify_resume_contract'):
            assert test+' ... ok' in result
        if stage == 'f2':
            assert 'bounded_sinks_keep_the_payload_and_retry_short_buffers ... ok' in result
            assert 'direct_bounds_and_input_length_are_checked_before_publication ... ok' in result
        if binary:
            assert 'weighted_record_matches_the_reference ... ok' in result
        tests[name] = [s.split()[1] for s in result.splitlines() if s.endswith(' ... ok')]
        evidence[name] = dict(source=pairs.digest(src), ir=key, offers=offers, plans=plans,
                              obj=pairs.digest(src.with_suffix('.o')))
    pairs.ENV.pop('CLUST_SEMANTIC')
    pairs.ENV.pop('TODO_PAIR_RECORDS')
    sources = inputs()
    for path in [pairs.ROOT/'compiler/service_plan.rs',pairs.ROOT/'runtime/service/src/lib.rs',
                 pairs.ROOT/'runtime/service/Cargo.toml',pairs.HERE.parent/'specializations/records.cl',
                 pairs.HERE/'semantic_bench.py',pairs.HERE/'service_bench.py']:
        sources[str(path.relative_to(pairs.ROOT))] = pairs.digest(path)
    data = dict(stage='f2',compiler=pairs.digest(compiler),script=pairs.digest(Path(__file__)),
                host=platform.platform(),sources=sources,tests=tests,evidence=evidence,
                binaries={key:pairs.digest(v) for key,v in paths.items()},samples=[],complete=False)
    save(OUT/'f2-build.json',data)
    return data,paths


def collect(data,paths,matched):
    cases = ['crud-long','get-long'] if matched else list(TESTS)
    dest = OUT/('f2-paired.json' if matched else 'f2-http.json')
    data = dict(data,samples=[],matched=matched)
    for r in range(ROUNDS+1):
        for case in order(r,len(cases),cases):
            connections,cycles = TESTS[case]
            pairs.ENV.pop('TODO_PAIR_READS',None)
            pairs.ENV.pop('TODO_PAIR_RECORDS',None)
            modes = ['f2','f1-rebuilt'] if matched else HTTP
            if case == 'records':
                pairs.ENV['TODO_PAIR_RECORDS'] = '1'
                modes = RECORDS
            elif case == 'get-long':
                pairs.ENV['TODO_PAIR_READS'] = '1'
            start = max(r-1,0) + cases.index(case)
            for pos,name in enumerate(order(start,len(modes),modes)):
                stats = pairs.sample(paths['hyper'],paths[name],MODES.get(name,'native-puro'),
                                     connections,cycles if r else min(4096,cycles))
                if r:
                    data['samples'].append(dict(mode=name,case=case,round=r,position=pos,
                                                requests=cycles*7,**stats))
            if case=='crud-long':
                print(dest.stem,r,{s['mode']:s['rps'] for s in data['samples']
                      if s['case']==case and s['round']==r},flush=True)
        data['complete'] = r == ROUNDS
        save(dest,data)
    summarize(dest)


def summarize(path):
    data = json.loads(path.read_text())
    matched = data['matched']
    rows = data['samples']
    assert data['complete'] and len(rows) == (64 if matched else 960)
    with path.with_suffix('.csv').open('w',newline='') as f:
        writer = csv.writer(f,lineterminator='\n')
        writer.writerow(['case','connections','requests_per_sample','rounds','mode',*runtime.METRICS,
                         'f2_rps_pct','low95','high95','f2_p99_pct','p99_low95','p99_high95'])
        for case,(connections,cycles) in TESTS.items():
            group = [s for s in rows if s['case']==case]
            if matched and case not in ('crud-long','get-long'):
                assert not group
                continue
            modes = ['f2','f1-rebuilt'] if matched else RECORDS if case=='records' else HTTP
            n = ROUNDS
            for name in modes:
                samples = [s for s in group if s['mode']==name]
                assert [s['round'] for s in samples] == list(range(1,n+1))
                assert sorted(s['position'] for s in samples)==sorted(list(range(len(modes)))*(n//len(modes)))
                for s in samples:
                    assert s['requests'] == cycles*7 and s['rps']==round(cycles*7*1e9/s['elapsed_ns'])
                    assert 0 < s['p50_us'] <= s['p95_us'] <= s['p99_us']
                    assert s['server_cpu_ms']>0 and s['peak_rss_bytes']>0
                values = [round(median(s[m] for s in samples),4) for m in runtime.METRICS]
                delta = [round(v,4) for m in ('rps','p99_us')
                         for v in runtime.paired(group,modes[0],name,m)]
                writer.writerow([case,connections,cycles*7,n,name,*values,*delta])
    print(path.stem,len(rows),'samples',sum(s['requests'] for s in rows),'verified replies',flush=True)


if __name__ == '__main__':
    if not __debug__ or platform.system() != 'Darwin' or platform.machine() != 'arm64':
        raise RuntimeError('Use Darwin arm64 and enable assertions')
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    if soft < 4096:
        resource.setrlimit(resource.RLIMIT_NOFILE,(4096,hard))
    data,paths = build(pairs.COMPILER)
    collect(data,paths,False)
    collect(data,paths,True)
