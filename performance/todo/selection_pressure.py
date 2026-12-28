"""Change the transport, payload or outstanding requests with a fixed dispatch path."""
import csv
import json
from pathlib import Path
import re
from statistics import median
import tempfile

from selection_probe import WORK, ARCHIVE, inputs, limit, order, pairs, runtime, save

# Connections, seven-request cycles, optional fixed number of bytes.
CASES = {**{str(n): (1024, 16384, n) for n in (16, 64, 128, 192, 256, 384, 512, 640, 768)},
         'mixed': (1024, 32768, None),
         'large': (1024, 16384, 960), 'batch': (1024, 32768, None),
         'light': (16, 8192, None), 'tcp': (64, 4096, None)}
ROUNDS = 12


def summarize(path):
    data = json.loads(path.read_text())
    assert len(data['samples']) == len(CASES)*ROUNDS*2
    with path.with_suffix('.csv').open('w', newline='') as dest:
        writer = csv.writer(dest, lineterminator='\n')
        metrics = ['rps', 'server_user_ms', 'server_kernel_ms', 'turns', 'client_cpu_ms']
        writer.writerow(['case', 'mode', *metrics, 'direct_pct', 'low95', 'high95'])
        for case, (count, cycles, _) in CASES.items():
            group = [s for s in data['samples'] if s['case'] == case]
            change = runtime.paired(group, 'direct', 'copy', 'rps')
            for mode in ('copy', 'direct'):
                rows = [s for s in group if s['mode'] == mode]
                assert [s['round'] for s in rows] == list(range(1, ROUNDS+1))
                assert sorted(s['position'] for s in rows) == [0]*6 + [1]*6
                assert all(s['rps'] == round(cycles*7*1e9/s['elapsed_ns'])
                           and s['turns']*64 >= (cycles+count)*7 and s['client_cpu_ms']>0 for s in rows)
                writer.writerow([case, mode, *[round(median(s[k] for s in rows), 4) for k in metrics],
                                 *(round(v, 4) for v in change)])
    print(path.with_suffix('.csv').read_text())


def child_ms():
    import resource
    r = resource.getrusage(resource.RUSAGE_CHILDREN)
    return 1000*(r.ru_utime+r.ru_stime)


def measure():
    limit()
    compiler = WORK/'frozen-f2'
    assert pairs.digest(compiler) == json.loads((ARCHIVE/'f2-http.json').read_text())['compiler']
    pairs.OUT = WORK/'pressure'
    pairs.OUT.mkdir(parents=True, exist_ok=True)
    pairs.ENV.update(CARGO_NET_OFFLINE='true', CARGO_BUILD_JOBS='4')
    client = pairs.build('record-client', compiler, 'client')
    pairs.ENV.update(CLUST_SEMANTIC='f2', TODO_PAIR_RECORDS='1')
    probe = pairs.build('record-probe', compiler, 'probe')
    pairs.ENV.pop('CLUST_SEMANTIC')
    data = dict(script=pairs.digest(Path(__file__)), sources=inputs(), client=pairs.digest(client),
                probe=pairs.digest(probe), compiler=pairs.digest(compiler), samples=[])
    for r in range(ROUNDS+1):
        for case in order(r, len(CASES), CASES):
            count, cycles, size = CASES[case]
            pairs.ENV.pop('TODO_RECORD_BYTES', None)
            pairs.ENV.pop('TODO_RECORD_BATCH', None)
            if size:
                pairs.ENV['TODO_RECORD_BYTES'] = str(size)
            if case == 'batch':
                pairs.ENV['TODO_RECORD_BATCH'] = '1'
            for pos, mode in enumerate(order(max(r-1, 0)+list(CASES).index(case), 2, ['copy', 'direct'])):
                pairs.ENV['TODO_RECORD_PROBE'] = 'count-'+mode
                with tempfile.TemporaryFile() as log:
                    start = child_ms()
                    stats = pairs.sample(client, probe, 'native-puro', count, cycles if r else 2048,
                                         stderr=log, split_cpu=True, tcp=case=='tcp')
                    cost = child_ms()-start-stats['server_cpu_ms']
                    log.seek(0)
                    turns, = re.findall(rb'RECORD_TURNS (\d+)', log.read())
                if r:
                    data['samples'].append(dict(mode=mode, round=r, case=case, position=pos,
                                                turns=int(turns), client_cpu_ms=round(cost, 3), **stats))
        save(WORK/'pressure.json', data)
        print('Pressure', r, flush=True)
    summarize(WORK/'pressure.json')


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Enable assertions')
    measure()
