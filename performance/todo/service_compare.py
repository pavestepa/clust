"""Isolate the incremental effect of the point-store plan on the measured binaries."""
import json
from pathlib import Path
import resource
from statistics import median

from service_bench import OUT, PRIOR, TESTS, pairs, runtime, save

STAGES = ('f0', 'f1')
CASES = ('crud-long', 'get-long')
ROUNDS = 16


def report(data):
    summary = {}
    for case in CASES:
        rows = [s for s in data['samples'] if s['case'] == case]
        for stage in STAGES:
            samples = [s for s in rows if s['mode'] == stage]
            assert [s['round'] for s in samples] == list(range(1, ROUNDS + 1))
            assert sum(s['position'] for s in samples) == ROUNDS // 2
            assert all(s['rps'] == round(7 * TESTS[case][1] * 1e9 / s['elapsed_ns'])
                       and 0 < s['p50_us'] <= s['p95_us'] <= s['p99_us'] for s in samples)
        summary[case] = {
            key: {**{stage: median(s[key] for s in rows if s['mode'] == stage)
                     for stage in STAGES},
                  'change_pct_low_high': runtime.paired(rows, 'f1', 'f0', key)}
            for key in runtime.METRICS}
    return summary


def compare():
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    if soft < 4096:
        resource.setrlimit(resource.RLIMIT_NOFILE, (4096, hard))
    host = PRIOR / 'host'
    executables = {s: OUT / (s + '-service') / 'candidate' for s in STAGES}
    hashes = {s: pairs.digest(p) for s, p in executables.items()}
    for stage in STAGES:
        run = json.loads((OUT / (stage + '-http.json')).read_text())
        assert run['complete'] and run['binaries']['candidate'] == hashes[stage]
        assert run['binaries']['hyper'] == pairs.digest(host)
    data = dict(binaries=hashes, host=pairs.digest(host), script=pairs.digest(Path(__file__)),
                samples=[], rounds=ROUNDS)
    for r in range(ROUNDS + 1):
        for case in (CASES if r % 2 else CASES[::-1]):
            connections, cycles = TESTS[case]
            pairs.ENV.pop('TODO_PAIR_READS', None)
            if case == 'get-long':
                pairs.ENV['TODO_PAIR_READS'] = '1'
            order = STAGES if (r + CASES.index(case)) % 4 in (1, 0) else STAGES[::-1]
            for pos, stage in enumerate(order):
                stats = pairs.sample(host, executables[stage], 'native-puro', connections,
                                     cycles if r else 4096)
                if r:
                    data['samples'].append(dict(mode=stage, case=case, round=r, position=pos,
                                                requests=cycles * 7, **stats))
    data['summary'] = report(data)
    save(OUT / 'paired.json', data)
    print(json.dumps(data['summary'], indent=2))


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Enable assertions')
    compare()
