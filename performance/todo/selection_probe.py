"""Isolate the F2 record ABI, Rust dispatch and transport in one diagnostic build."""
import csv
import json
from pathlib import Path
import resource
from statistics import median
import subprocess as sp

from service_bench import OUT, PRIOR, inputs, order, pairs, runtime, save

WORK = OUT/'f3'
ARCHIVE = pairs.HERE.parent/'results/2026-12-27/buffers'
MODES = ['f1', 'f2', 'inline-copy', 'inline-direct', 'call-copy', 'call-direct',
         'switch-copy', 'switch-direct']
ROUNDS = 24


def limit():
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    if soft < 4096:
        resource.setrlimit(resource.RLIMIT_NOFILE, (4096, hard))


def summarize(path):
    data = json.loads(path.read_text())
    rows = data['samples']
    assert len(rows) == ROUNDS * len(MODES)
    assert len(data['replay']) == ROUNDS*2
    with path.with_suffix('.csv').open('w', newline='') as dest:
        writer = csv.writer(dest, lineterminator='\n')
        metrics = ['rps', 'p99_us', 'server_user_ms', 'server_kernel_ms', 'server_cpu_ms']
        writer.writerow(['mode', *metrics, 'vs_first_in_pair_pct', 'low95', 'high95'])
        for i, mode in enumerate(MODES):
            group = [s for s in rows if s['mode'] == mode]
            assert [s['round'] for s in group] == list(range(1, ROUNDS+1))
            assert sorted(s['position'] for s in group) == sorted(list(range(len(MODES)))*3)
            assert all(s['rps'] == round(s['requests']*1e9 / s['elapsed_ns'])
                       and abs(s['server_cpu_ms']-s['server_user_ms']-s['server_kernel_ms']) < 0.002
                       for s in group)
            change = runtime.paired(rows, mode, MODES[i-i%2], 'rps')
            writer.writerow([mode, *[round(median(s[k] for s in group), 4) for k in metrics],
                             *(round(v, 4) for v in change)])
    for mode in ('copy', 'direct'):
        group = [s for s in data['replay'] if s['mode'] == mode]
        assert [s['round'] for s in group] == list(range(1, ROUNDS+1))
        assert sorted(s['position'] for s in group) == [0]*12 + [1]*12
        print('Replay ns/record', mode, median(s['ns']/s['calls'] for s in group))
    print(path.with_suffix('.csv').read_text())


def measure():
    limit()
    ref = json.loads((ARCHIVE/'f2-http.json').read_text())
    host = PRIOR/'host'
    compiler = WORK/'frozen-f2'
    assert pairs.digest(compiler) == ref['compiler']
    assert pairs.digest(host) == ref['binaries']['hyper']
    pairs.OUT = WORK/'study'
    pairs.OUT.mkdir(parents=True, exist_ok=True)
    pairs.ENV.update(CARGO_NET_OFFLINE='true', CARGO_BUILD_JOBS='4',
                     CLUST_SEMANTIC='f2', TODO_PAIR_RECORDS='1')
    probe = pairs.build('record-probe', compiler, 'probe')
    pairs.ENV.pop('CLUST_SEMANTIC')
    binaries = {'f1': OUT/'f1-service/records', 'f2': OUT/'f2-service/records-f2'}
    for stage, exe in binaries.items():
        assert pairs.digest(exe) == ref['binaries']['records-'+stage]
    result = sp.check_output([probe, '--ignored', 'replay_records', '--nocapture'], text=True, env=pairs.ENV)
    replay = []
    for line in result.splitlines():
        if line.startswith('RECORD '):
            _, r, pos, direct, n, ns = line.split()
            replay.append(dict(mode='direct' if direct == 'true' else 'copy', round=int(r),
                               position=int(pos), calls=int(n), ns=int(ns)))
    assert len(replay) == 48
    data = dict(script=pairs.digest(Path(__file__)), sources=inputs(), replay=replay,
                host=ref['binaries']['hyper'], compiler=ref['compiler'], probe=pairs.digest(probe),
                binaries={s:pairs.digest(p) for s,p in binaries.items()}, samples=[])
    for r in range(ROUNDS+1):
        for pos, mode in enumerate(order(max(r-1, 0), len(MODES), MODES)):
            if mode in binaries:
                pairs.ENV.pop('TODO_RECORD_PROBE', None)
            else:
                pairs.ENV['TODO_RECORD_PROBE'] = mode
            stats = pairs.sample(host, binaries.get(mode, probe), 'native-puro', 1024,
                                 32768 if r else 4096, split_cpu=True)
            if r:
                data['samples'].append(dict(mode=mode, round=r, position=pos, requests=229376, **stats))
        save(WORK/'probe.json', data)
        if r % 4 == 0:
            print('Record probe', r, flush=True)
    summarize(WORK/'probe.json')


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Enable assertions')
    measure()
