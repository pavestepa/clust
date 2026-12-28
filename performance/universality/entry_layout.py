"""Vary only link order within a selector on the A8.2 live-output programs."""
from pathlib import Path
from statistics import median
import subprocess as sp
import tempfile

import entries as e
from entry_focus import kernel, symbol
from semantic import HERE, NAMES, OUT, ROOT, build, digest, measure, paired

MODES = ('a8', e.STAGE)
ORDERS = {'first': ['graph', *NAMES[:-1]], 'last': NAMES}


def summarize(data):
    assert data['complete'] and len(data['samples']) == 4 * 48
    stats = {}
    for layout in ORDERS:
        groups = {}
        for mode in MODES:
            name = 'layout-' + layout + '-' + mode
            rows = [r for r in data['samples'] if r['mode'] == name]
            assert [r['round'] for r in rows] == list(range(1, 49))
            assert sorted(r['position'] for r in rows) == sorted(list(range(4)) * 12)
            assert all(r['ns'] > 0 and r['peak_rss_bytes'] > 0 for r in rows)
            groups[mode] = rows
        scale = data['cases']['graph']['reps'] * 1000
        times = {m: round(median(r['ns'] for r in rows) / scale, 5) for m, rows in groups.items()}
        stats[layout] = dict(us=times, ratio=list(paired(groups['a8'], groups[e.STAGE])))
    return stats


def run():
    guard = e.read(e.WORK/'guard.json')
    ref = guard['build']
    oracle = e.WORK/'guard.bin'
    assert digest(oracle) == ref['answers'] and digest(e.COMPILER) == ref['compiler']
    deps = sorted({str(p.parent) for p in (ROOT/'target/release/build').glob('*/*/out/*.rlib')
                   if p.name.startswith(('libbitflags-', 'liberrno-', 'liblibc-', 'librustix-'))})
    lib = 'target/release/libclust_runtime.rlib'
    assert digest(ROOT/lib) == e.read(e.WORK/'a8.2.json')['build']['sources'][lib]
    links = ['--extern', 'clust_runtime='+lib, '-Ldependency='+str(ROOT/'target/release'),
             *['-Ldependency='+p for p in deps]]
    info = dict(compiler=ref['compiler'], script=digest(Path(__file__)), answers=digest(oracle),
                fixtures=ref['fixtures'], order=ORDERS, sources={}, objects={}, address={}, binaries={})
    # The source path is part of panic diagnostics. Reuse it across both
    # selectors. Each pair of executables uses the very same object files.
    with tempfile.TemporaryDirectory(dir=e.WORK) as tmp:
        for mode in MODES:
            objects = {}
            for case in NAMES:
                src = Path(tmp)/(case+'.cl')
                src.write_text(kernel(case, 'cl'))
                assert digest(src) == ref['sources'][case]['cl']
                info['sources'][case] = digest(src)
                objects[case] = src.with_suffix('.o')
                e.builds.compile_one(mode, 'cl', False, src, objects[case], [])
            info['objects'][mode] = {case: digest(obj) for case, obj in objects.items()}
            for layout, names in ORDERS.items():
                name = 'layout-' + layout + '-' + mode
                dest = OUT/name
                args = ['-Clink-arg='+str(objects[case]) for case in names]
                build.run(*build.RUST, '-Coverflow-checks=yes', *links, HERE/'driver.rs',
                          *args, '-Clink-arg=-lc++', '-o', dest)
                info['address'][name] = symbol(dest)
                info['binaries'][name] = digest(dest)
                assert int(sp.check_output([dest, 'verify', oracle], timeout=60)) == 1040
    assert info['objects']['a8']['graph'] == info['objects'][e.STAGE]['graph']
    modes = ['layout-first-a8', 'layout-last-a8.2', 'layout-first-a8.2', 'layout-last-a8']
    plan = dict(guard['cases']['graph'], modes=modes, rounds=48)
    path = e.WORK/'layout.json'
    measure.rotate(info, None, {'graph': plan}, path, False)
    data = e.read(path)
    data['comparisons'] = summarize(data)
    e.save(path, data)
    print(info['address'], data['comparisons'], flush=True)


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Assertions required')
    e.setup()
    run()
