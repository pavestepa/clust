"""Cross-check all A4-A6 selectors in one release build on the standalone Todo app."""
import csv
import json
from pathlib import Path
from statistics import median

from advance_bench import ARCHIVE, STAGES, WORK as OUT
from service_bench import PRIOR, handler, order, pairs, runtime, save
from service_replay import HERE, PROGRAM, WORK, bench, replay, steady

RUN = [*STAGES, 'f3', 'f2', 'f1', 'a3', 'puro', 'coli', 'hyper', 'arm64']
EMIT = ['default', 'coli', 'a3', 'f3', *STAGES]
CASES = {'crud': (lambda: bench.corpus(2048), 4*len(RUN)), 'steady': (steady, 2*len(RUN))}


def summarize(path):
    data = json.loads(path.read_text())
    cost = 'modules' in data
    with path.with_suffix('.csv').open('w', newline='') as dest:
        writer = csv.writer(dest, lineterminator='\n')
        writer.writerow(['case', 'mode', 'rounds', 'emit_ms' if cost else 'rps',
                         'peak_rss_bytes', 'vs_f3_pct', 'low95', 'high95'])
        for name in data['modules'] if cost else CASES:
            if cost:
                rows = data['modules'][name]['samples']
                modes, rounds, metric = EMIT, 3 * len(EMIT), 'ms'
            else:
                case = data[name]
                modes, rounds, metric = RUN, CASES[name][1], 'rps'
                assert list(case['samples']) == modes
                assert len({v for k, v in case['output_sha256'].items() if k != 'hyper'}) == 1
                rows = [dict(round=i+1, mode=s, rps=case['requests']*1000/sample['ms'], **sample)
                        for s, group in case['samples'].items() for i, sample in enumerate(group)]
            assert len(rows) == rounds * len(modes)
            for mode in modes:
                group = [s for s in rows if s['mode'] == mode]
                assert [s['round'] for s in group] == list(range(1, rounds+1))
                assert all(s[metric] > 0 and s['peak_rss_bytes'] > 0 for s in group)
                if cost:
                    assert sorted(s['position'] for s in group) == sorted(list(range(len(modes)))*3)
                change = runtime.paired(rows, mode, 'f3', metric)
                writer.writerow([name, mode, rounds, round(median(s[metric] for s in group), 5),
                                 median(s['peak_rss_bytes'] for s in group), *(round(v, 4) for v in change)])


def measure_replay():
    replay.OUT = OUT
    ref = json.loads((ARCHIVE/'replay.json').read_text())
    exes = {k: WORK / ('rust/release/todo-hyper' if k == 'hyper' else k) for k in RUN[6:]}
    exes.update({k: HERE/k for k in RUN[3:6]})
    assert {k: pairs.digest(p) for k, p in exes.items()} == ref['binaries']
    data = dict(compiler=pairs.digest(pairs.COMPILER), script=pairs.digest(Path(__file__)), evidence={})
    modes = {}
    for stage in STAGES:
        exe = OUT/('replay-'+stage)
        ir = exe.with_suffix('.ll')
        env = dict(replay.CLUST_ENV, CLUST_PURO='optimize', CLUST_SEMANTIC=stage)
        cmd = [pairs.COMPILER, 'emit-llvm', PROGRAM, '--release', '--overflow-checks=on']
        with ir.open('wb') as dest:
            bench.run(cmd, stdout=dest, env=env)
        key, plans = handler(pairs.COMPILER, PROGRAM, stage)
        assert key == pairs.digest(ir)
        data['evidence'][stage] = dict(ir=key, plans=plans, same_ir=key == ref['ir'])
        bench.run([*bench.CLANG, ir, WORK/'transport.o', '-o', exe])
        bench.check_errors(exe)
        bench.check_boundaries(exe)
        replay.verify_limit(exe, 4096)
        modes[stage] = exe
    modes.update({k: exes[k] for k in RUN[3:]})
    data['binaries'] = {k: pairs.digest(p) for k, p in modes.items()}
    for case, (generate, rounds) in CASES.items():
        data[case] = replay.replay(modes, *generate(), rounds)
        assert data[case]['input_sha256'] == ref[case]['input_sha256']
        for name in exes:
            assert data[case]['output_sha256'][name] == ref[case]['output_sha256'][name]
    path = OUT/'replay.json'
    save(path, data)
    summarize(path)


def measure_cost():
    handlers, = (PRIOR/'pairs/release/build').rglob('out/nativePuro.cl')
    inputs = {'http': handlers, 'application': PROGRAM, 'primary': pairs.ROOT/'target/semantic/kernels.cl',
              'equivalent': pairs.ROOT/'target/semantic/equivalent.cl'}
    ref = json.loads((ARCHIVE/'cost.json').read_text())['modules']
    data = dict(compiler=pairs.digest(pairs.COMPILER), script=pairs.digest(Path(__file__)), modules={})
    output = OUT/'timed.ll'
    for name, source in inputs.items():
        assert pairs.digest(source) == ref[name]['source']
        keys, rows = {}, []
        for r in range(3*len(EMIT)+1):
            for pos, mode in enumerate(order(max(0, r-1), len(EMIT), EMIT)):
                env = dict(replay.CLUST_ENV, CLUST_PURO='off' if mode == 'coli' else 'optimize')
                if mode not in ('default', 'coli'):
                    env['CLUST_SEMANTIC'] = mode
                cmd = [pairs.COMPILER, 'emit-llvm', source, '--release', '--overflow-checks=on']
                with output.open('wb') as dest:
                    ms, rss = bench.timed(cmd, env, dst=dest)
                key = pairs.digest(output)
                if r:
                    assert keys[mode] == key
                    rows.append(dict(mode=mode, round=r, position=pos, ms=round(ms, 5), peak_rss_bytes=rss))
                else:
                    keys[mode] = key
                    if mode not in STAGES:
                        assert key == ref[name]['hashes'][mode], (name, mode)
        data['modules'][name] = dict(source=pairs.digest(source), hashes=keys, samples=rows)
        print(name, len(rows), flush=True)
    path = OUT/'cost.json'
    save(path, data)
    summarize(path)


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Enable assertions')
    OUT.mkdir(exist_ok=True, parents=True)
    measure_replay()
    measure_cost()
