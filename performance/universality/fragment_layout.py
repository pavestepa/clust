"""Repeat the result-edit graph comparison with controlled object order."""
from pathlib import Path
from statistics import median
import subprocess as sp
import tempfile

from semantic import OUT, HERE, ROOT, NAMES, build, digest, measure, paired
from fragments import COMPILER, WORK, builds, read, save


def symbol(exe):
    rows = sp.check_output(['nm', '-n', exe], text=True).splitlines()
    address, = [row.split()[0] for row in rows if row.endswith(' T _graph')]
    return address


def run():
    control = read(WORK/'edits.json')['build']
    assert digest(COMPILER) == control['compiler']
    data = dict(compiler=digest(COMPILER), script=digest(Path(__file__)),
                fixtures=control['fixtures'], modules={}, binaries={}, address={})
    deps = sorted({str(p.parent) for p in (ROOT/'target/release/build').glob('*/*/out/*.rlib')
                   if p.name.startswith(('libbitflags-', 'liberrno-', 'liblibc-', 'librustix-'))})
    links = ['--extern', 'clust_runtime=target/release/libclust_runtime.rlib',
             '-Ldependency='+str(ROOT/'target/release'), *['-Ldependency='+p for p in deps]]
    for mode in ('a7', 'a8'):
        data['modules'][mode] = {}
        original = 'edit-'+mode
        assert digest(OUT/original) == control['binaries'][original]
        data['binaries'][original] = control['binaries'][original]
        with tempfile.TemporaryDirectory(dir=WORK) as tmp:
            args = []
            for case in ('graph', *[k for k in NAMES if k!='graph']):
                src = Path(tmp)/(case+'.cl')
                src.write_text(builds.kernel(case, 'cl')[1])
                assert digest(src)==control['inputs'][case]['cl'][1]
                obj = src.with_suffix('.o')
                builds.compile_one(mode, 'cl', False, src, obj, [])
                data['modules'][mode][case] = dict(ir=digest(src.with_suffix('.ll')), object=digest(obj))
                args.append('-Clink-arg='+str(obj))
            name = 'first-'+mode
            build.run(*build.RUST, '-Coverflow-checks=yes', *links, HERE/'driver.rs',
                      *args, '-Clink-arg=-lc++', '-o', OUT/name)
            assert int(sp.check_output([OUT/name, 'verify', WORK/'edited.bin'], timeout=60)) == 1040
            data['binaries'][name] = digest(OUT/name)
    data['address'] = {name:symbol(OUT/name) for name in data['binaries']}
    print('Graph symbol', data['address'], flush=True)
    print('Identical graph IR and object', data['modules']['a7']['graph']==data['modules']['a8']['graph'], flush=True)
    plan = read(WORK/'edits.json')['cases']['graph']
    plan.update(modes=['edit-a7','first-a8','edit-a8','first-a7'], rounds=48)
    path = WORK/'layout.json'
    measure.rotate(data, None, {'graph':plan}, path, False)
    result = read(path)
    result['comparisons'] = summarize(result)
    save(path, result)
    print(result['comparisons'], flush=True)


def summarize(result):
    assert result['complete']
    summary = {}
    for layout in ('edit', 'first'):
        rows = {}
        for mode in ('a7','a8'):
            group = [s for s in result['samples'] if s['mode']==layout+'-'+mode]
            assert [s['round'] for s in group]==list(range(1,49))
            assert sorted(s['position'] for s in group)==sorted(list(range(4))*12)
            rows[mode] = group
        calls = result['cases']['graph']['reps']
        times = {m:round(median(s['ns'] for s in group)/calls/1000,5) for m,group in rows.items()}
        summary[layout] = dict(us=times, ratio=list(paired(rows['a7'], rows['a8'])))
    return summary


if __name__=='__main__':
    if not __debug__:
        raise RuntimeError('Assertions required')
    run()
