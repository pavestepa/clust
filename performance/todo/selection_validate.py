"""Evaluate the frozen F3 cutoffs with production dispatch on fresh loads."""
import csv
import json
from pathlib import Path
from statistics import median

from selection_probe import WORK, PRIOR, limit, order, pairs, runtime, save

# All steps use the same set of warmed connections. The client varies the
# active subset without creating a new server or resetting its owner.
RAMP = [(16, 4096), (256, 4096), (1024, 8192), (64, 4096)]
CASES = {**{str(n): (1024, 16384) for n in (96, 320, 383, 384, 800)},
         'mixed': (1024, 32768), 'batch': (1024, 32768),
         'ramp': (1024, sum(work for _, work in RAMP)),
         'tcp': (64, 4096), 'tcp-http': (64, 4096), 'repeat': (1024, 32768)}
MODES = ['f3', 'f2', 'f1']
# The common-runtime comparison had a wide interval on the original mix.
# Freeze a separate run before measuring. Retain the first series as well.
ROUNDS = {case: 48 if case == 'repeat' else 12 for case in CASES}


def summarize(path):
    data = json.loads(path.read_text())
    rows = data['samples']
    assert len(rows) == sum(ROUNDS.values())*len(MODES)
    with path.with_suffix('.csv').open('w', newline='') as dest:
        writer = csv.writer(dest, lineterminator='\n')
        metrics = ['rps', 'p99_us', 'server_user_ms', 'server_kernel_ms', 'peak_rss_bytes']
        writer.writerow(['case', 'mode', 'rounds', *metrics, 'f3_pct', 'low95', 'high95'])
        for case, (count, cycles) in CASES.items():
            group = [s for s in rows if s['case'] == case]
            for mode in MODES:
                samples = [s for s in group if s['mode'] == mode]
                assert [s['round'] for s in samples] == list(range(1, ROUNDS[case]+1))
                assert sorted(s['position'] for s in samples) == sorted(list(range(3))*(ROUNDS[case]//3))
                for s in samples:
                    assert s['rps'] == round(cycles*7*1e9/s['elapsed_ns'])
                    assert s['requests'] == cycles*7 and s['connections'] == count
                    assert 0 < s['p50_us'] <= s['p95_us'] <= s['p99_us']
                    if case == 'ramp':
                        assert [(p['active'], p['requests']) for p in s['phases']] == [
                            (active, 7*work) for active, work in RAMP]
                        assert sum(p['elapsed_ns'] for p in s['phases']) == s['elapsed_ns']
                change = runtime.paired(group, 'f3', mode, 'rps')
                writer.writerow([case, mode, ROUNDS[case], *[round(median(s[k] for s in samples), 4) for k in metrics],
                                 *(round(v, 4) for v in change)])
    print(len(rows), 'validation samples', sum(s['requests'] for s in rows), 'verified replies', flush=True)


def measure():
    limit()
    ref = json.loads((WORK/'http.json').read_text())
    control = json.loads((WORK/'pressure.json').read_text())
    client = WORK/'pressure/client'
    host = PRIOR/'host'
    assert pairs.digest(client) == control['client']
    assert pairs.digest(host) == ref['binaries']['hyper']
    data = dict(script=pairs.digest(Path(__file__)), compiler=ref['compiler'], client=control['client'],
                host=pairs.digest(host), binaries={}, samples=[])
    for prefix in ('', 'records-'):
        for mode in MODES:
            name = prefix+mode+('' if mode == 'f3' else '-current')
            key = pairs.digest(WORK/'servers'/name)
            assert key == ref['binaries'][name]
            data['binaries'][name] = key
    path = WORK/'validation.json'
    for r in range(max(ROUNDS.values())+1):
        for case in order(r, len(CASES), CASES):
            if r > ROUNDS[case]:
                continue
            count, cycles = CASES[case]
            for key in ('TODO_RECORD_BYTES', 'TODO_RECORD_BATCH', 'TODO_PAIR_RECORDS'):
                pairs.ENV.pop(key, None)
            binary = case != 'tcp-http'
            if binary:
                pairs.ENV['TODO_PAIR_RECORDS'] = '1'
            if case.isdigit():
                pairs.ENV['TODO_RECORD_BYTES'] = case
            if case == 'batch':
                pairs.ENV['TODO_RECORD_BATCH'] = '1'
            for pos, mode in enumerate(order(max(r-1, 0)+list(CASES).index(case), 3, MODES)):
                name = ('records-' if binary else '')+mode+('' if mode == 'f3' else '-current')
                driver = host if case in ('tcp-http', 'repeat') else client
                stats = pairs.sample(driver, WORK/'servers'/name, 'native-puro', count,
                                     cycles if r or case == 'ramp' else 2048, split_cpu=True,
                                     ramp=RAMP if case == 'ramp' else None, tcp=case.startswith('tcp'))
                if r:
                    data['samples'].append(dict(mode=mode, round=r, case=case, position=pos,
                                                connections=count, requests=cycles*7, **stats))
        save(path, data)
        print('Validation', r, flush=True)
    summarize(path)


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Enable assertions')
    measure()
