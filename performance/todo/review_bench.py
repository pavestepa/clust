"""A7 against A6 and all network controls, with a separate application replay."""
import argparse
import csv
import json
from pathlib import Path
import platform
from statistics import median

import advance_bench as network
import advance_replay as app
from service_bench import MODES, TESTS, order, pairs, runtime, save

WORK = network.OUT/'review'
ARCHIVE = pairs.HERE.parent/'results/2026-12-27/advance'
STAGES = ['a7', 'a6', 'a5', 'a4']
RUN = [*STAGES, *app.RUN[3:]]


def schedule(case):
    if case == 'records':
        return 28, ['records-a7', 'records-a6', *network.RECORDS]
    return 22, ['a7', 'a6', *network.HTTP]


def collect():
    network.limit()
    # Use the same build path to keep embedded diagnostics comparable.
    info, paths = network.build(pairs.COMPILER, 'a7')
    old = json.loads((ARCHIVE/'a6-http.json').read_bytes())
    for name in ('a6', 'records-a6'):
        path = network.WORK/'servers'/name
        assert pairs.digest(path) == old['binaries'][name]
        paths[name] = path
        info['binaries'][name] = pairs.digest(path)
    dest = WORK/'a7-http.json'
    data = dict(info, samples=[], runner=pairs.digest(Path(__file__)))
    cases = list(TESTS)
    rounds = max(schedule(c)[0] for c in cases)
    for r in range(rounds+1):
        for case in order(r, len(cases), cases):
            n, modes = schedule(case)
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
    rows = data['samples']
    assert data['complete'] and len(rows) == sum(schedule(c)[0]*len(schedule(c)[1]) for c in TESTS)
    with path.with_suffix('.csv').open('w', newline='') as f:
        writer = csv.writer(f, lineterminator='\n')
        writer.writerow(['case', 'connections', 'requests_per_sample', 'rounds', 'mode', *network.METRICS,
                         'gain_pct', 'low95', 'high95', 'p99_pct', 'p99_low95', 'p99_high95'])
        for case, (connections, cycles) in TESTS.items():
            group = [s for s in rows if s['case'] == case]
            n, modes = schedule(case)
            for name in modes:
                samples = [s for s in group if s['mode'] == name]
                assert [s['round'] for s in samples] == list(range(1, n+1))
                assert sorted(s['position'] for s in samples) == sorted(list(range(len(modes)))*(n//len(modes)))
                for s in samples:
                    assert s['requests'] == cycles*7 and s['rps'] == round(cycles*7*1e9/s['elapsed_ns'])
                    assert 0 < s['p50_us'] <= s['p95_us'] <= s['p99_us']
                    assert s['server_cpu_ms'] > 0 and s['peak_rss_bytes'] > 0
                values = [round(median(s[m] for s in samples), 4) for m in network.METRICS]
                delta = [round(v, 4) for m in ('rps', 'p99_us')
                         for v in runtime.paired(group, modes[0], name, m)]
                writer.writerow([case, connections, cycles*7, n, name, *values, *delta])
    print(path.stem, len(rows), 'samples', sum(s['requests'] for s in rows), 'verified replies', flush=True)


def setup_replay():
    # Preserve the frozen controls. Only build the four application candidates.
    app.OUT = WORK
    app.STAGES = STAGES
    app.RUN = RUN
    app.EMIT = ['default', 'coli', 'a3', 'f3', 'a4', 'a5', 'a6', 'a7']
    app.CASES = {k:(fn, (4 if k == 'crud' else 2)*len(RUN)) for k, (fn, _) in app.CASES.items()}


def replay():
    setup_replay()
    ref = json.loads((ARCHIVE/'replay.json').read_bytes())
    modes = {}
    evidence = {}
    app.replay.OUT = WORK
    for stage in STAGES:
        exe = WORK/('replay-'+stage)
        ir = exe.with_suffix('.ll')
        env = dict(app.replay.CLUST_ENV, CLUST_PURO='optimize', CLUST_SEMANTIC=stage)
        cmd = [pairs.COMPILER, 'emit-llvm', app.PROGRAM, '--release', '--overflow-checks=on']
        with ir.open('wb') as dest:
            app.bench.run(cmd, stdout=dest, env=env)
        key, plans = app.handler(pairs.COMPILER, app.PROGRAM, stage)
        assert pairs.digest(ir) == key == ref['evidence']['a6']['ir']
        evidence[stage] = dict(ir=key, plans=plans)
        app.bench.run([*app.bench.CLANG, ir, app.WORK/'transport.o', '-o', exe])
        app.bench.check_errors(exe)
        app.bench.check_boundaries(exe)
        app.replay.verify_limit(exe, 4096)
        modes[stage] = exe
    for k in RUN[len(STAGES):]:
        path = app.HERE/k if k in ('f3','f2','f1') else app.WORK/('rust/release/todo-hyper' if k=='hyper' else k)
        assert pairs.digest(path) == ref['binaries'][k]
        modes[k] = path
    data = dict(compiler=pairs.digest(pairs.COMPILER), script=pairs.digest(Path(__file__)),
                binaries={k: pairs.digest(p) for k, p in modes.items()}, evidence=evidence)
    for case, (generate, rounds) in app.CASES.items():
        data[case] = app.replay.replay(modes, *generate(), rounds)
        assert data[case]['input_sha256'] == ref[case]['input_sha256']
        for k in modes:
            assert data[case]['output_sha256'][k] == ref[case]['output_sha256'].get(k, ref[case]['output_sha256']['a6'])
    path = WORK/'replay.json'
    save(path, data)
    app.summarize(path)


if __name__ == '__main__':
    if not __debug__ or platform.system() != 'Darwin' or platform.machine() != 'arm64':
        raise RuntimeError('Use Darwin ARM64 with assertions enabled')
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['network','application','cost'])
    WORK.mkdir(exist_ok=True, parents=True)
    action = parser.parse_args().action
    if action == 'network':
        collect()
    elif action == 'application':
        replay()
    else:
        setup_replay()
        app.measure_cost()
