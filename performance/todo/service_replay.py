"""Check the ordinary Clust application, including its own routing and storage."""
import csv
import json
from pathlib import Path
from statistics import median

from service_bench import ARCHIVE, OUT, handler, pairs, runtime, save
from semantic_replay import PROGRAM, WORK, bench, replay, steady

HERE = OUT / 'sequential'
MODES = ['candidate', 'a3', 'puro', 'coli', 'hyper', 'arm64']


def summarize(path):
    data = json.loads(path.read_text())
    with path.with_suffix('.csv').open('w', newline='') as dest:
        writer = csv.writer(dest, lineterminator='\n')
        writer.writerow(['case', 'mode', 'rounds', 'requests', 'rps', 'peak_rss_bytes',
                         'candidate_rps_pct', 'low95', 'high95'])
        for case, rounds in [('crud', 24), ('steady', 12)]:
            run = data[case]
            assert list(run['samples']) == MODES
            assert run['output_sha256']['candidate'] == run['output_sha256']['a3']
            samples = []
            for name, entries in run['samples'].items():
                assert len(entries) == rounds
                for i, row in enumerate(entries):
                    assert row['ms'] > 0 and row['peak_rss_bytes'] > 0
                    samples.append(dict(round=i+1, mode=name, rps=run['requests']*1000/row['ms']))
            for name, entries in run['samples'].items():
                rates = [s['rps'] for s in samples if s['mode'] == name]
                change = runtime.paired(samples, 'candidate', name, 'rps')
                writer.writerow([case, name, rounds, run['requests'], round(median(rates), 2),
                                 median(s['peak_rss_bytes'] for s in entries),
                                 *(round(x, 4) for x in change)])


def measure(compiler):
    HERE.mkdir(exist_ok=True, parents=True)
    replay.OUT = HERE
    ref = json.loads((ARCHIVE / 'replay.json').read_text())
    exes = {k: WORK / ('rust/release/todo-hyper' if k == 'hyper' else k) for k in MODES[1:]}
    assert {k: pairs.digest(p) for k, p in exes.items()} == ref['binaries']
    for name in ('clust/main.cl', 'transport.c', 'backend_bench.py', 'bench.py', 'sustained.py'):
        assert pairs.digest(pairs.HERE / name) == ref['sources'][name]
    for stage in ('f0', 'f1'):
        exe = HERE / stage
        ir = exe.with_suffix('.ll')
        env = dict(replay.CLUST_ENV, CLUST_PURO='optimize', CLUST_SEMANTIC=stage)
        cmd = [compiler, 'emit-llvm', PROGRAM, '--release', '--overflow-checks=on']
        with ir.open('wb') as dest:
            bench.run(cmd, stdout=dest, env=env)
        key, plans = handler(compiler, PROGRAM, stage)
        assert key == pairs.digest(ir) == ref['evidence']['a3']['ir']
        bench.run([*bench.CLANG, ir, WORK / 'transport.o', '-o', exe])
        bench.check_errors(exe)
        bench.check_boundaries(exe)
        replay.verify_limit(exe, 4096)
        modes = dict(candidate=exe, **exes)
        data = dict(stage=stage, compiler=pairs.digest(compiler), script=pairs.digest(Path(__file__)),
                    ir=key, plans=plans, binaries={k: pairs.digest(p) for k, p in modes.items()})
        for case, generate, rounds in [('crud', lambda: bench.corpus(2048), 24), ('steady', steady, 12)]:
            data[case] = replay.replay(modes, *generate(), rounds)
            assert data[case]['input_sha256'] == ref[case]['input_sha256']
            for name in MODES[1:]:
                assert data[case]['output_sha256'][name] == ref[case]['output_sha256'][name]
        path = OUT / (stage + '-replay.json')
        save(path, data)
        summarize(path)


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Enable assertions')
    measure(pairs.COMPILER)
