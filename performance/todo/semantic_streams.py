"""Check whether the optional R12 service changes the compiler comparison."""
import csv
import json
from pathlib import Path
from statistics import median
import subprocess as sp

from semantic_bench import OUT, handler, order, pairs, runtime, save, verified_build

WORK = OUT / 'r12'
FLAGS = 'control,r7,r8,r9,r11,r12'
CYCLES = 131072


def builds():
    info = verified_build()
    WORK.mkdir(exist_ok=True, parents=True)
    pairs.OUT = WORK
    pairs.ENV.update(CARGO_NET_OFFLINE='true', CARGO_BUILD_JOBS='4',
                     TODO_RUNTIME_STAGE='r345c', TODO_STREAM_TRIAL=FLAGS)
    handlers = {}
    for mode in ('puro', 'a3'):
        selector = 'a3' if mode == 'a3' else None
        compiler = OUT / (mode + '-compiler')
        assert pairs.digest(compiler) == info['compiler' if selector else 'previous']
        if selector:
            pairs.ENV['CLUST_SEMANTIC'] = selector
        exe = pairs.build('native', compiler, mode)
        pairs.ENV.pop('CLUST_SEMANTIC', None)
        src, = (WORK / 'pairs/release/build').rglob('out/nativePuro.cl')
        key, plans = handler(compiler, src, selector)
        assert pairs.digest(src.with_suffix('.ll')) == key
        assert bool(selector) == any(s.startswith('LIRA ') for s in plans)
        result = sp.check_output([exe], text=True, env=pairs.ENV)
        for test in ('verify_resume_contract', 'typed_pipeline_and_bad_suffix',
                     'sparse_and_dense_replies_match_the_original_store'):
            assert test + ' ... ok' in result
        handlers[mode] = dict(compiler=pairs.digest(compiler), binary=pairs.digest(exe),
                              source=pairs.digest(src), ir=key, plans=plans,
                              obj=pairs.digest(src.with_suffix('.o')))
    assert handlers['a3']['source'] == handlers['puro']['source']
    modes = {'a3-r12': (WORK / 'a3', 'native-puro')}
    if handlers['a3']['binary'] != handlers['puro']['binary']:
        modes['puro-r12'] = (WORK / 'puro', 'native-puro')
    modes.update({'a3-default': (OUT / 'a3', 'native-puro'), 'hyper': (OUT / 'host', 'hyper'),
                  'arm64': (OUT / 'arm64', 'arm64-server')})
    pairs.ENV.pop('TODO_STREAM_TRIAL')
    pairs.ENV.pop('TODO_RUNTIME_STAGE')
    extra = [pairs.HERE.parent / 'specializations' / n for n in ('records.cl', 'view.cl', 'index.rs')]
    extra.extend([pairs.HERE / 'async_pg/borrowed.cl', Path(__file__)])
    data = dict(flags=FLAGS, handlers=handlers, rounds=len(modes) * (3 if len(modes) == 4 else 2),
                sources={str(f.relative_to(pairs.ROOT)): pairs.digest(f) for f in extra},
                binaries={k: pairs.digest(v[0]) for k, v in modes.items()}, samples=[])
    return data, modes


def summarize(path):
    data = json.loads(path.read_text())
    rows, modes = data['samples'], data['binaries']
    rounds = data['rounds']
    assert len(rows) == rounds * len(modes)
    assert rounds in (10, 12) and rounds % len(modes) == 0
    if 'puro-r12' not in modes:
        assert data['handlers']['a3']['binary'] == data['handlers']['puro']['binary']
    with path.with_suffix('.csv').open('w', newline='') as f:
        writer = csv.writer(f, lineterminator='\n')
        writer.writerow(['mode', *runtime.METRICS, 'a3_r12_rps_pct', 'low95', 'high95'])
        for mode in modes:
            group = [s for s in rows if s['mode'] == mode]
            assert [s['round'] for s in group] == list(range(1, rounds + 1))
            assert sorted(s['position'] for s in group) == sorted(list(range(len(modes))) * (rounds // len(modes)))
            for s in group:
                assert s['connections'] == 1024 and s['requests'] == 7 * CYCLES
                assert s['rps'] == round(s['requests'] * 1e9 / s['elapsed_ns'])
                assert 0 < s['p50_us'] <= s['p95_us'] <= s['p99_us']
            writer.writerow([mode, *[round(median(s[m] for s in group), 4) for m in runtime.METRICS],
                             *[round(x, 4) for x in runtime.paired(rows, 'a3-r12', mode, 'rps')]])


def main():
    data, modes = builds()
    print(data['binaries'], flush=True)
    for r in range(data['rounds'] + 1):
        for pos, mode in enumerate(order(max(r-1, 0), len(modes), modes)):
            exe, variant = modes[mode]
            stats = pairs.sample(OUT / 'host', exe, variant, 1024, CYCLES if r else 4096)
            if r:
                data['samples'].append(dict(mode=mode, round=r, position=pos, connections=1024,
                                            requests=7 * CYCLES, **stats))
        print('R12 round', r, flush=True)
    path = OUT / 'r12.json'
    save(path, data)
    summarize(path)


if __name__ == '__main__':
    if not __debug__:
        raise SystemExit('Enable assertions')
    main()
