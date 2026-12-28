"""Measure checked LLVM emission and peak compiler RSS in rotating rounds."""
import csv
from hashlib import sha256
import json
from pathlib import Path
from statistics import median

from service_bench import ARCHIVE, OUT, PRIOR, order, pairs, runtime, save
from semantic_replay import PROGRAM, bench, replay

MODES = ('frozen', 'default', 'coli', 'a3', 'f0', 'f1')
ROUNDS = len(MODES) * 3


def summarize(path):
    data = json.loads(path.read_text())
    with path.with_suffix('.csv').open('w', newline='') as dest:
        writer = csv.writer(dest, lineterminator='\n')
        writer.writerow(['module', 'mode', 'rounds', 'emit_ms', 'peak_rss_bytes',
                         'time_vs_a3_pct', 'low95', 'high95'])
        for name, result in data['modules'].items():
            rows = result['samples']
            assert len(rows) == ROUNDS * len(MODES)
            for mode in MODES:
                group = [s for s in rows if s['mode'] == mode]
                assert [s['round'] for s in group] == list(range(1, ROUNDS+1))
                assert sorted(s['position'] for s in group) == sorted(list(range(len(MODES)))*3)
                assert all(s['ms'] > 0 and s['peak_rss_bytes'] > 0 for s in group)
                change = runtime.paired(rows, mode, 'a3', 'ms')
                writer.writerow([name, mode, ROUNDS, round(median(s['ms'] for s in group), 5),
                                 median(s['peak_rss_bytes'] for s in group),
                                 *(round(x, 4) for x in change)])


def measure():
    previous = PRIOR / 'puro-compiler'
    ref = json.loads((ARCHIVE / 'replay.json').read_text())
    assert pairs.digest(previous) == ref['compilers']['previous']
    handlers, = (PRIOR / 'pairs/release/build').rglob('out/nativePuro.cl')
    assert pairs.digest(handlers) == ref['compile_handlers']['source']
    inputs = {'http': handlers, 'application': PROGRAM, 'primary': pairs.ROOT / 'target/semantic/kernels.cl',
              'equivalent': pairs.ROOT / 'target/semantic/equivalent.cl'}
    data = dict(compiler=pairs.digest(pairs.COMPILER), previous=pairs.digest(previous),
                script=pairs.digest(Path(__file__)), modules={})
    output = OUT / 'timed.ll'
    for name, source in inputs.items():
        keys, logical, samples = {}, {}, []
        for r in range(ROUNDS+1):
            for pos, mode in enumerate(order(max(0, r-1), len(MODES), MODES)):
                compiler = previous if mode == 'frozen' else pairs.COMPILER
                env = dict(replay.CLUST_ENV, CLUST_PURO='off' if mode == 'coli' else 'optimize')
                if mode in ('a3', 'f0', 'f1'):
                    env['CLUST_SEMANTIC'] = mode
                cmd = [compiler, 'emit-llvm', source, '--release', '--overflow-checks=on']
                with output.open('wb') as dest:
                    ms, rss = bench.timed(cmd, env, dst=dest)
                key = pairs.digest(output)
                if r:
                    assert keys[mode] == key
                    samples.append(dict(mode=mode, round=r, position=pos, ms=round(ms, 5),
                                        peak_rss_bytes=rss))
                else:
                    keys[mode] = key
                    body = b''.join(line for line in output.read_bytes().splitlines(keepends=True)
                                    if not line.startswith((b'; clust.service.', b'; clust.points.')))
                    logical[mode] = sha256(body).hexdigest()
        assert keys['default'] == keys['frozen']
        assert logical['f0'] == logical['f1'] == keys['a3']
        data['modules'][name] = dict(source=pairs.digest(source), hashes=keys, samples=samples)
        print(name, len(samples), flush=True)
    path = OUT / 'cost.json'
    save(path, data)
    summarize(path)


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Enable assertions')
    measure()
