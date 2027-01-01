"""Recheck input-only records against a rebuilt F1 and both original binaries."""
import csv
import json
from pathlib import Path
import resource
from statistics import median
import subprocess as sp

from service_bench import OUT, PRIOR, TESTS, order, pairs, runtime, save

MODES = ['new-f2', 'new-f1', 'records-f2', 'records-f1']
ROUNDS = 24


def summarize(path):
    data = json.loads(path.read_text())
    rows = data['samples']
    assert len(rows) == ROUNDS * len(MODES)
    with path.with_suffix('.csv').open('w', newline='') as dest:
        writer = csv.writer(dest, lineterminator='\n')
        writer.writerow(['mode', *runtime.METRICS, 'new_f2_vs_row_pct', 'low95', 'high95'])
        for mode in MODES:
            group = [s for s in rows if s['mode'] == mode]
            assert [s['round'] for s in group] == list(range(1, ROUNDS+1))
            assert sorted(s['position'] for s in group) == sorted(list(range(len(MODES)))*6)
            assert all(s['rps'] == round(7 * TESTS['records'][1] * 1e9 / s['elapsed_ns'])
                       and 0 < s['p50_us'] <= s['p95_us'] <= s['p99_us'] for s in group)
            change = runtime.paired(rows, 'new-f2', mode, 'rps')
            writer.writerow([mode, *[median(s[k] for s in group) for k in runtime.METRICS],
                             *(round(v, 4) for v in change)])


def measure():
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    if soft < 4096:
        resource.setrlimit(resource.RLIMIT_NOFILE, (4096, hard))
    ref = json.loads((OUT/'f2-http.json').read_text())
    host = PRIOR/'host'
    executables = {'records-f1': OUT/'f1-service/records', 'records-f2': OUT/'f2-service/records-f2'}
    assert pairs.digest(host) == ref['binaries']['hyper']
    assert pairs.digest(pairs.COMPILER) == ref['compiler']
    for name, exe in executables.items():
        assert pairs.digest(exe) == ref['binaries'][name]
    pairs.OUT = OUT/'f2-record-control'
    pairs.OUT.mkdir(parents=True, exist_ok=True)
    pairs.ENV.update(CARGO_NET_OFFLINE='true', CARGO_BUILD_JOBS='4', TODO_PAIR_RECORDS='1')
    ir = {}
    for stage in ['f1', 'f2']:
        pairs.ENV['CLUST_SEMANTIC'] = stage
        name = 'new-'+stage
        exe = pairs.build('native', pairs.COMPILER, name)
        src, = (pairs.OUT/'pairs/release/build').rglob('out/nativePuro.cl')
        assert pairs.digest(src) == ref['evidence']['records-f2']['source']
        code = src.with_suffix('.ll')
        assert ('@copied_record.clust.f2(' in code.read_text()) == (stage == 'f2')
        result = sp.check_output([exe], env=pairs.ENV, text=True)
        assert 'weighted_record_matches_the_reference ... ok' in result
        executables[name] = exe
        ir[name] = pairs.digest(code)
    pairs.ENV.pop('CLUST_SEMANTIC')
    data = dict(binaries={s: pairs.digest(p) for s, p in executables.items()}, ir=ir,
                compiler=ref['compiler'], host=pairs.digest(host), script=pairs.digest(Path(__file__)), samples=[])
    count, cycles = TESTS['records']
    for r in range(ROUNDS+1):
        for pos, name in enumerate(order(max(r-1, 0), len(MODES), MODES)):
            stats = pairs.sample(host, executables[name], 'native-puro', count, cycles if r else 4096)
            if r:
                data['samples'].append(dict(mode=name, round=r, position=pos, requests=7*cycles, **stats))
    path = OUT/'f2-records.json'
    save(path, data)
    summarize(path)
    print(path.with_suffix('.csv').read_text())


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Enable assertions')
    measure()
