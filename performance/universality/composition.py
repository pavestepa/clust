"""Re-run the A8.2 controls with A8.3. Keep the archived runners unchanged."""
import argparse
import contextlib
import csv
import io
from pathlib import Path
import platform
import shutil
import subprocess as sp
import tempfile

import entries as e
from entries import COMPILER, NAMES, advance, builds, todo, read, save
from semantic import HERE, ROOT, OUT, build, digest, emit, measure

STAGE = 'a8.3'
PRIOR = 'a8.2'
ARCHIVE = HERE.parent/'results/2026-12-28/entries'
WORK = OUT/'composition'
SERVICE = ROOT/'target/service/composition'
MODES = [STAGE, *e.MODES]
RUNNER = Path(__file__)


def schedule(name, stage=STAGE):
    assert stage == STAGE
    binary = name == 'records'
    prefix = 'records-' if binary else ''
    modes = [prefix+stage, prefix+PRIOR, *e.f.schedule(name)[1]]
    return (4 if binary else 2)*len(modes), modes


def setup():
    e.setup()
    advance.STAGES.append(STAGE)
    builds.MODES.insert(0, STAGE)
    builds.WORK = WORK
    todo.WORK = SERVICE
    todo.STAGES.insert(0, STAGE)
    todo.RUN.insert(0, STAGE)
    todo.schedule = schedule
    todo.setup_replay()
    todo.app.EMIT.extend(['a8', PRIOR, STAGE])
    # The edited-source helper derives rotation length from this list.
    e.f.EDIT_MODES = MODES
    e.MODES = MODES
    e.STAGE = STAGE


def cpu():
    for prefix in ('', 'alt-'):
        old = read(ARCHIVE/(prefix+PRIOR+'.json'))['build']
        for k, sha in old['binaries'].items():
            assert digest(OUT/k) == sha, k
        advance.run(COMPILER, STAGE, prefix)
        stem = prefix+STAGE
        data = read(OUT/(stem+'.json'))
        info = data['build']
        info.update(runner=digest(RUNNER), object=digest(OUT/(stem+'-app.o')))
        assert info['fixtures'] == old['fixtures']
        assert all(info['binaries'][k] == v for k,v in old['binaries'].items())
        save(WORK/(stem+'.json'), data)
        shutil.copyfile(OUT/(stem+'.csv'), WORK/(stem+'.csv'))
        print(stem, 'same object as A8.2', info['object'] == old['object'], flush=True)


def network():
    driver = todo.network
    driver.limit()
    info, paths = driver.build(COMPILER, STAGE)
    ref = read(ARCHIVE/(PRIOR+'-http.json'))
    for prefix in ('', 'records-'):
        for old in ('a6', 'a7', 'a8', PRIOR):
            name = prefix+old
            paths[name] = driver.WORK/'servers'/name
            info['binaries'][name] = digest(paths[name])
    assert all(info['binaries'][k] == v for k,v in ref['binaries'].items())
    info['runner'] = digest(RUNNER)
    driver.WORK = SERVICE
    driver.schedule = schedule
    driver.summarize = todo.summarize
    driver.collect(info, paths)


def summarize(path, prefix='edit-'):
    with contextlib.redirect_stdout(io.StringIO()):
        e.summarize_edits(path, prefix)
    with path.with_suffix('.csv').open() as stream:
        for row in csv.DictReader(stream):
            if row['mode'] == PRIOR:
                print(row['case'], 'A8.3 / A8.2', row['candidate_ratio'], row['low95'], row['high95'])


def edits():
    # Keep every measured A8.2 control byte for byte. Materialize the
    # identical source for both selectors to compare IR without path noise.
    info = read(ARCHIVE/'edits.json')['build']
    previous = info['binaries']
    for name,key in previous.items():
        assert digest(OUT/name)==key
    oracle = e.f.WORK/'edited.bin'
    assert digest(oracle)==info['answers']
    for key, fixture in info['fixtures'].items():
        assert digest(OUT/(key+'.bin'))==fixture['sha256']
    lib = 'target/release/libclust_runtime.rlib'
    assert digest(ROOT/lib)==read(ARCHIVE/(PRIOR+'.json'))['build']['sources'][lib]
    deps = sorted({str(p.parent) for p in (ROOT/'target/release/build').glob('*/*/out/*.rlib')
                   if p.name.startswith(('libbitflags-', 'liberrno-', 'liblibc-', 'librustix-'))})
    links = ['--extern','clust_runtime='+lib,'-Ldependency='+str(ROOT/'target/release'),
             *['-Ldependency='+p for p in deps]]
    with tempfile.TemporaryDirectory(dir=WORK) as tmp:
        args = []
        info['plans'][STAGE] = {}
        info['same_path'] = {}
        for case in NAMES:
            source = Path(tmp)/(case+'.cl')
            source.write_text(builds.kernel(case,'cl')[1])
            assert digest(source)==info['inputs'][case]['cl'][1]
            obj = source.with_suffix('.o')
            hashes = {}
            for mode in (PRIOR,STAGE):
                builds.compile_one(mode,'cl',False,source,obj,[])
                hashes[mode] = [digest(source.with_suffix('.ll')),digest(obj)]
            ir,report = emit(COMPILER,STAGE,True,source)
            assert ir==source.with_suffix('.ll').read_bytes()
            info['plans'][STAGE][case] = [s for s in report.splitlines()
                                          if s.startswith(('SEM ','LIRA ','SEAL ','ARCO '))]
            info['same_path'][case] = hashes
            args.append('-Clink-arg='+str(obj))
        dest = OUT/('edit-'+STAGE)
        build.run(*build.RUST, '-Coverflow-checks=yes', *links, HERE/'driver.rs',
                  *args, '-Clink-arg=-lc++','-o',dest)
        previous[dest.name] = digest(dest)
    for name in previous:
        assert int(sp.check_output([OUT/name,'verify',oracle],timeout=60))==1040
    info.update(compiler=digest(COMPILER),runner=digest(RUNNER))
    path = WORK/'edits.json'
    measure.rotate(info,None,e.plan_for('edit-'),path,False)
    summarize(path)


if __name__ == '__main__':
    if not __debug__ or platform.system() != 'Darwin' or platform.machine() != 'arm64':
        raise RuntimeError('Use Darwin ARM64 with assertions enabled')
    actions = {'cpu':cpu, 'network':network, 'application':todo.replay, 'cost':todo.app.measure_cost,
               'builds':lambda:builds.collect(WORK/'builds.json', builds.CASES), 'edits':edits}
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=list(actions))
    args = parser.parse_args()
    setup()
    WORK.mkdir(exist_ok=True, parents=True)
    SERVICE.mkdir(exist_ok=True, parents=True)
    actions[args.action]()
