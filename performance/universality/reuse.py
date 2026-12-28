"""Measure A8.4 against the frozen A8.3 controls. Run each action separately."""
import argparse
import contextlib
import csv
import io
from pathlib import Path
import platform
import re
import shutil
import subprocess as sp
import tempfile

import composition as c
from composition import COMPILER, NAMES, advance, builds, todo, read, save
from semantic import HERE, OUT, ROOT, digest, emit, measure, build
from semantic_bench import order
import compose_focus as focus
import compose_records as records
import compose_checks as checks
import compose_release as release

STAGE, PRIOR = 'a8.4', 'a8.3'
MODES = [STAGE, *c.MODES]
WORK = OUT/'reuse'
SERVICE = ROOT/'target/service/reuse'
ARCHIVE = HERE.parent/'results/2026-12-28/composition'
RUNNER = Path(__file__)


def schedule(name, stage=STAGE):
    assert stage == STAGE
    binary = name == 'records'
    prefix = 'records-' if binary else ''
    modes = [prefix+m for m in (STAGE, PRIOR, 'a8.2')] + c.e.f.schedule(name)[1]
    return (4 if binary else 2)*len(modes), modes


def setup():
    # Extend the historical drivers in this process only. Keep the prior
    # scripts and archives byte identical for independent reproduction.
    c.setup()
    advance.STAGES.append(STAGE)
    builds.MODES.insert(0, STAGE)
    builds.WORK = WORK
    todo.WORK = SERVICE
    todo.STAGES.insert(0, STAGE)
    todo.RUN.insert(0, STAGE)
    todo.schedule = schedule
    todo.setup_replay()
    todo.app.EMIT.extend(['a8', 'a8.2', PRIOR, STAGE])
    c.e.f.EDIT_MODES = c.e.MODES = c.MODES = MODES
    c.e.STAGE = c.STAGE = release.STAGE = STAGE
    c.PRIOR = release.PRIOR = PRIOR
    c.ARCHIVE = release.ARCHIVE = ARCHIVE
    c.WORK = release.WORK = WORK
    c.SERVICE = release.SERVICE = SERVICE
    c.RUNNER = RUNNER
    c.summarize = summarize
    checks.MODES = (PRIOR, STAGE)
    checks.WORK = WORK


def comparisons(path, control):
    with path.with_suffix('.csv').open() as stream:
        for row in csv.DictReader(stream):
            if row['mode'] == control:
                print(row['case'], STAGE, '/', PRIOR, row['candidate_ratio'], row['low95'], row['high95'])


def summarize(path, prefix='edit-'):
    with contextlib.redirect_stdout(io.StringIO()):
        c.e.summarize_edits(path, prefix)
    comparisons(path, PRIOR)


def cpu():
    for prefix in ('', 'alt-'):
        old = read(ARCHIVE/(prefix+PRIOR+'.json'))['build']
        for name, key in old['binaries'].items():
            assert digest(OUT/name) == key, name
        advance.run(COMPILER, STAGE, prefix)
        stem = prefix+STAGE
        data = read(OUT/(stem+'.json'))
        info = data['build']
        info.update(runner=digest(RUNNER), object=digest(OUT/(stem+'-app.o')))
        assert info['fixtures'] == old['fixtures']
        assert all(info['binaries'][k]==v for k,v in old['binaries'].items())
        save(WORK/(stem+'.json'), data)
        shutil.copyfile(OUT/(stem+'.csv'), WORK/(stem+'.csv'))
        comparisons(WORK/(stem+'.json'), PRIOR+'-app')
        print(stem, 'same object as', PRIOR, info['object']==old['object'], flush=True)


def network():
    driver = todo.network
    driver.limit()
    info, paths = driver.build(COMPILER, STAGE)
    ref = read(ARCHIVE/(PRIOR+'-http.json'))
    for name, key in ref['binaries'].items():
        if name not in paths:
            paths[name] = driver.WORK/'servers'/name
            info['binaries'][name] = digest(paths[name])
        assert info['binaries'][name]==key
    info['runner'] = digest(RUNNER)
    driver.WORK = SERVICE
    driver.schedule = schedule
    driver.summarize = todo.summarize
    driver.collect(info, paths)


@contextlib.contextmanager
def original_origins():
    # Panic locations include the absolute path even in optimized objects.
    # Recover the path from the already verified A8.3 binary so that a
    # byte-for-byte comparison also covers those embedded locations.
    parent = OUT/'composition'
    strings = sp.check_output(['strings',OUT/('composed-first-'+PRIOR)])
    pattern = re.escape(str(parent).encode())+rb'/(tmp[a-z0-9_]{8})/graph\.cl'
    name, = set(re.findall(pattern, strings))
    folder = parent/name.decode('ascii')
    folder.mkdir(mode=0o700, exist_ok=False)
    try:
        yield folder
    finally:
        for case in NAMES:
            for suffix in ('.cl','.ll','.o'):
                (folder/(case+suffix)).unlink(missing_ok=True)
        folder.rmdir()


def paired():
    ref = read(ARCHIVE/'paired.json')['build']
    assert ref['script']==digest(Path(focus.__file__)) and ref['checks']==digest(Path(checks.__file__))
    oracle = OUT/'composition/paired.bin'
    assert digest(oracle)==ref['answers']
    info = {k:ref[k] for k in ('sources','fixtures','answers','cases_per_build','checks','objects')}
    info.update(compiler=digest(COMPILER), script=digest(RUNNER), binaries={}, graph={}, plans={},
                compilation=[], driver=ref['script'])
    for k, f in info['fixtures'].items():
        assert digest(OUT/(k+'.bin'))==f['sha256']
    for name,key in ref['binaries'].items():
        if name.startswith('composed-first-') or name=='composed-last-'+PRIOR:
            assert digest(OUT/name)==key
            assert int(sp.check_output([OUT/name, 'verify', oracle], timeout=60))==1040
            info['binaries'][name] = key
            info['graph'][name] = ref['graph'][name]
    lib = 'target/release/libclust_runtime.rlib'
    assert digest(ROOT/lib)==read(ARCHIVE/(PRIOR+'.json'))['build']['sources'][lib]
    deps = sorted({str(p.parent) for p in (ROOT/'target/release/build').glob('*/*/out/*.rlib')
                   if p.name.startswith(('libbitflags-', 'liberrno-', 'liblibc-', 'librustix-'))})
    links = ['--extern','clust_runtime='+lib,'-Ldependency='+str(ROOT/'target/release'),
             *['-Ldependency='+p for p in deps]]
    with original_origins() as tmp:
        objs = {}
        for case in NAMES:
            path = Path(tmp)/(case+'.cl')
            path.write_text(focus.kernel(case,'cl'))
            assert digest(path)==info['sources'][case]['cl']
            obj = path.with_suffix('.o')
            builds.compile_one(STAGE,'cl',False,path,obj,[])
            objs[case] = obj
            if case in focus.FOCUS:
                for mode in (PRIOR,STAGE):
                    ir, log = emit(COMPILER, mode, True, path)
                    assert ir==path.with_suffix('.ll').read_bytes() and 'composed fragments=2' in log
                    info['plans'].setdefault(mode,{})[case] = [s for s in log.splitlines()
                        if s.startswith(('LIRA A8 ', 'ARCO A8.3 ', 'ARCO A8.4 '))]
        info['objects'][STAGE] = {case:digest(obj) for case,obj in objs.items()}
        assert info['objects'][STAGE]==info['objects'][PRIOR]
        for position in ('first','last'):
            focus.link(info,STAGE,objs,position,links,oracle)
    for case in focus.FOCUS:
        for i in range(len(MODES)+1):
            for pos,mode in enumerate(order(max(0,i-1),len(MODES),MODES)):
                lang = {'rust':'rs','cpp':'cpp','arm64':'s'}.get(mode,'cl')
                with tempfile.TemporaryDirectory(dir=WORK) as tmp:
                    src = Path(tmp)/(case+'.'+lang)
                    src.write_text(focus.kernel(case,lang))
                    assert digest(src)==info['sources'][case][lang]
                    stat = builds.compile_one(mode,lang,False,src,src.with_suffix('.o'),[])
                    if i:
                        info['compilation'].append(dict(mode=mode,case=case,round=i,position=pos,**stat))
    dest = WORK/'paired.json'
    plan = c.e.plan_for('composed-first-')
    measure.rotate(info,None,plan,dest,False)
    summarize(dest,'composed-first-')
    names = ['composed-'+k+'-'+m for k,m in (('first',PRIOR),('last',STAGE),('first',STAGE),('last',PRIOR))]
    layout = WORK/'layout.json'
    control = {k:info[k] for k in ('compiler','script','objects','graph','binaries','fixtures','answers')}
    measure.rotate(control,None,{'graph':dict(plan['graph'],modes=names,rounds=48)},layout,False)
    raw = read(layout)
    raw['comparisons'] = focus.layout_summary(raw)
    save(layout,raw)
    print(raw['comparisons'])


if __name__ == '__main__':
    if not __debug__ or platform.system()!='Darwin' or platform.machine()!='arm64':
        raise RuntimeError('Use Darwin ARM64 with assertions enabled')
    actions = {'cpu':cpu, 'network':network, 'application':todo.replay, 'cost':todo.app.measure_cost,
               'builds':lambda:builds.collect(WORK/'builds.json', builds.CASES), 'edits':c.edits,
               'paired':paired, 'separators':records.run, 'parity':release.parity, 'bootstrap':release.bootstrap}
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action',choices=list(actions))
    args = parser.parse_args()
    setup()
    WORK.mkdir(exist_ok=True,parents=True)
    SERVICE.mkdir(exist_ok=True,parents=True)
    actions[args.action]()
