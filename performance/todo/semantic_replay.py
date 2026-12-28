"""Measure full Clust application code separately from the concurrent Todo driver."""
import csv
import json
from pathlib import Path
from statistics import median

import backend_bench as replay
import bench
from semantic_bench import OUT, handler, order, pairs, runtime, save, verified_build
from sustained import steady

WORK = OUT / 'sequential'
PROGRAM = pairs.HERE / 'clust/main.cl'
MODES = ('a3', 'puro', 'coli', 'hyper', 'arm64')


def binaries():
    env = dict(pairs.ENV, CARGO_BUILD_JOBS='4')
    bench.run(['cargo', 'build', '--release', '--locked', '--offline', '--bin', 'todo-hyper',
               '--manifest-path', 'axum/Cargo.toml', '--target-dir', WORK / 'rust'], env=env)
    bench.run([*bench.CLANG, '-c', 'transport.c', '-o', WORK / 'transport.o'])
    bench.run([*bench.CLANG, 'direct.s', '-o', WORK / 'arm64'])
    executables = {}
    evidence = {}
    for mode in MODES[:3]:
        exe = WORK / mode
        ir = exe.with_suffix('.ll')
        compiler = OUT / ('puro-compiler' if mode == 'puro' else 'a3-compiler')
        stage = 'a3' if mode == 'a3' else None
        settings = dict(replay.CLUST_ENV, CLUST_PURO='off' if mode == 'coli' else 'optimize')
        if stage:
            settings['CLUST_SEMANTIC'] = stage
        cmd = [compiler, 'emit-llvm', PROGRAM, '--release', '--overflow-checks=on']
        with ir.open('wb') as dest:
            bench.run(cmd, stdout=dest, env=settings)
        key, plans = handler(compiler, PROGRAM, stage, mode != 'coli')
        assert key == pairs.digest(ir)
        bench.run([*bench.CLANG, ir, WORK / 'transport.o', '-o', exe])
        asm = exe.with_suffix('.s')
        bench.run([*bench.CLANG, '-S', ir, '-o', asm])
        bench.check_errors(exe)
        bench.check_boundaries(exe)
        replay.verify_limit(exe, 4096)
        evidence[mode] = dict(ir=key, assembly=pairs.digest(asm), plans=plans)
        executables[mode] = exe
    assert handler(pairs.COMPILER, PROGRAM, None)[0] == evidence['puro']['ir']
    v3, _ = handler(pairs.COMPILER, PROGRAM, 'v3')
    evidence['v3'] = dict(ir=v3)
    executables.update(hyper=WORK / 'rust/release/todo-hyper', arm64=WORK / 'arm64')
    print('Application IR', {k: v['ir'][:12] for k, v in evidence.items()}, flush=True)
    return executables, evidence


def emit_cost(source, hashes):
    # Compare both selectors on the new compiler and repeat with the archived one.
    settings = {'frozen': (OUT / 'puro-compiler', 'optimize', 'off'),
                'default': (OUT / 'a3-compiler', 'optimize', 'off'),
                'a3': (OUT / 'a3-compiler', 'optimize', 'a3'),
                'coli': (OUT / 'a3-compiler', 'off', 'off')}
    observations = []
    for r in range(17):
        for pos, key in enumerate(order(max(r - 1, 0), len(settings), settings)):
            compiler, mode, stage = settings[key]
            env = dict(replay.CLUST_ENV, CLUST_PURO=mode)
            if stage != 'off':
                env['CLUST_SEMANTIC'] = stage
            cmd = [compiler, 'emit-llvm', source, '--release', '--overflow-checks=on']
            dest = WORK / 'timed.ll'
            with dest.open('wb') as f:
                ms, rss = bench.timed(cmd, env, dst=f)
            assert pairs.digest(dest) == hashes['puro' if key in ('frozen', 'default') else key]['ir']
            if r:
                observations.append(dict(round=r, position=pos, mode=key, ms=round(ms, 5),
                                         peak_rss_bytes=rss))
    return dict(source=pairs.digest(source), samples=observations,
                change_vs_default=runtime.paired(observations, 'a3', 'default', 'ms'))


def summarize(path):
    data = json.loads(path.read_text())
    output = []
    for workload in ('crud', 'steady'):
        info = data[workload]
        count = info['requests']
        expected = 20 if workload == 'crud' else 10
        assert list(info['samples']) == list(MODES)
        group = []
        for mode, rows in info['samples'].items():
            assert len(rows) == expected
            for i, row in enumerate(rows):
                assert row['ms'] > 0 and row['peak_rss_bytes'] > 0
                group.append(dict(round=i+1, mode=mode, rps=1000 * count / row['ms']))
        for mode, rows in info['samples'].items():
            rates = [s['rps'] for s in group if s['mode'] == mode]
            delta = runtime.paired(group, 'a3', mode, 'rps')
            output.append([workload, mode, count, expected, round(median(rates), 2),
                           median(r['ms'] for r in rows), median(r['peak_rss_bytes'] for r in rows),
                           *(round(v, 4) for v in delta)])
    with path.with_suffix('.csv').open('w', newline='') as f:
        writer = csv.writer(f, lineterminator='\n')
        writer.writerow(['workload', 'mode', 'requests_per_sample', 'rounds', 'rps',
                         'ms', 'peak_rss_bytes', 'a3_rps_pct', 'low95', 'high95'])
        writer.writerows(output)


def main():
    info = verified_build()
    assert pairs.digest(OUT / 'a3-compiler') == info['compiler']
    assert pairs.digest(OUT / 'puro-compiler') == info['previous']
    WORK.mkdir(exist_ok=True, parents=True)
    replay.OUT = WORK
    bench.ENV = replay.CLUST_ENV
    executables, evidence = binaries()
    files = ['clust/main.cl', 'transport.c', 'direct.s', 'backend_bench.py', 'bench.py',
             'sustained.py', 'domain.rs', 'axum/Cargo.lock', 'axum/Cargo.toml', 'axum/build.rs',
             'axum/src/api.rs', 'axum/src/hyper_server.rs', 'semantic_replay.py', 'semantic_bench.py']
    data = dict(sources={f: pairs.digest(pairs.HERE / f) for f in files},
                binaries={name: pairs.digest(p) for name, p in executables.items()},
                compilers={k: info[k] for k in ('compiler', 'previous')}, evidence=evidence)
    data['crud'] = replay.replay(executables, *bench.corpus(2048), 20)
    data['steady'] = replay.replay(executables, *steady(), 10)
    data['compile_application'] = emit_cost(PROGRAM, evidence)
    src, = (OUT / 'pairs/release/build').rglob('out/nativePuro.cl')
    # One common source path and exported names for every compiler timing.
    handlers = dict(info['handlers'])
    handlers['coli'] = dict(ir=handler(pairs.COMPILER, src, None, False)[0])
    data['compile_handlers'] = emit_cost(src, handlers)
    path = OUT / 'replay.json'
    save(path, data)
    summarize(path)


if __name__ == '__main__':
    if not __debug__:
        raise SystemExit('Enable assertions')
    main()
