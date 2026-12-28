"""Measure A8.2 with A8.1 and the earlier frozen controls in every rotation."""
import argparse
import csv
from pathlib import Path
import platform
import shutil
from statistics import median
import subprocess as sp
import tempfile

import fragments as f
from fragments import COMPILER, NAMES, build, builds, advance, todo, read, save
from semantic import OUT, ROOT, HERE, digest, emit, measure, paired

ARCHIVE = HERE.parent/'results/2026-12-28/fragments'
WORK = OUT/'entries'
SERVICE = ROOT/'target/service/entries'
RUNNER = Path(__file__)
STAGE = 'a8.2'
MODES = [STAGE, *f.EDIT_MODES]


def schedule(name, stage=STAGE):
    assert stage==STAGE
    records = name=='records'
    modes = [('records-' if records else '')+stage, *f.schedule(name)[1]]
    return (4 if records else 2)*len(modes), modes


def setup():
    f.setup()
    advance.STAGES.append(STAGE)
    f.EDIT_MODES = MODES
    builds.MODES.insert(0,STAGE)
    builds.WORK = WORK
    todo.WORK = SERVICE
    todo.STAGES.insert(0,STAGE)
    todo.RUN.insert(0,STAGE)
    todo.schedule = schedule
    todo.setup_replay()
    todo.app.EMIT.extend(['a8',STAGE])


def cpu():
    for prefix in ('','alt-'):
        old = read(ARCHIVE/(prefix+'a8.json'))['build']
        for k in ('a4','a5','a6'):
            assert digest(OUT/(prefix+k+'.json'))==digest(f.review.ARCHIVE/(prefix+k+'.json'))
        assert read(OUT/(prefix+'a8.json'))['build']['binaries']==old['binaries']
        advance.run(COMPILER,STAGE,prefix)
        stem = prefix+STAGE
        data = read(OUT/(stem+'.json'))
        info = data['build']
        info.update(runner=digest(RUNNER),object=digest(OUT/(stem+'-app.o')))
        assert info['fixtures']==old['fixtures']
        assert all(info['binaries'][k]==v for k,v in old['binaries'].items())
        save(WORK/(stem+'.json'),data)
        shutil.copyfile(OUT/(stem+'.csv'),WORK/(stem+'.csv'))
        print(stem, 'same object as A8.1',info['object']==old['object'],flush=True)


def network():
    driver = todo.network
    driver.limit()
    info, paths = driver.build(COMPILER,STAGE)
    ref = read(ARCHIVE/'a8-http.json')
    for prefix in ('','records-'):
        for old in ('a6','a7','a8'):
            name = prefix+old
            paths[name] = driver.WORK/'servers'/name
            info['binaries'][name] = digest(paths[name])
    assert all(info['binaries'][k]==v for k,v in ref['binaries'].items())
    info['runner'] = digest(RUNNER)
    driver.WORK = SERVICE
    driver.schedule = schedule
    driver.summarize = todo.summarize
    driver.collect(info,paths)


def edits():
    # Keep every measured A8.1 control byte for byte. Materialize the
    # identical source for both selectors to compare IR without path noise.
    info = read(ARCHIVE/'edits.json')['build']
    previous = info['binaries']
    for name,key in previous.items():
        assert digest(OUT/name)==key
    oracle = f.WORK/'edited.bin'
    assert digest(oracle)==info['answers']
    for key, fixture in info['fixtures'].items():
        assert digest(OUT/(key+'.bin'))==fixture['sha256']
    lib = 'target/release/libclust_runtime.rlib'
    assert digest(ROOT/lib)==read(ARCHIVE/'a8.json')['build']['sources'][lib]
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
            for mode in ('a8',STAGE):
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
    measure.rotate(info,None,f.edited_plan(),path,False)
    summarize_edits(path)


def plan_for(prefix):
    return {k:dict(v,modes=[prefix+m for m in MODES]) for k,v in f.edited_plan().items()}


def summarize_edits(path,prefix='edit-'):
    data = read(path)
    plan = plan_for(prefix)
    assert data['complete'] and plan==data['cases']
    assert len(data['samples'])==sum(v['rounds']*len(MODES) for v in plan.values())
    with path.with_suffix('.csv').open('w',newline='') as out:
        writer=csv.writer(out,lineterminator='\n')
        writer.writerow(['case','mode','rounds','calls','median_us','candidate_ratio','low95','high95','process_mib'])
        for key,case in plan.items():
            samples=[s for s in data['samples'] if s['test']==key]
            groups={m:[s for s in samples if s['mode']==prefix+m] for m in MODES}
            for mode,rows in groups.items():
                assert [s['round'] for s in rows]==list(range(1,case['rounds']+1))
                assert sorted(s['position'] for s in rows)==sorted(list(range(len(groups)))*3)
                assert all(s['ns']>0 and s['peak_rss_bytes']>0 for s in rows)
                us=round(median(s['ns'] for s in rows)/case['reps']/1000,5)
                mib=round(median(s['peak_rss_bytes'] for s in rows)/2**20,3)
                writer.writerow([key,mode,len(rows),case['reps'],us,*paired(rows,groups[STAGE]),mib])
            print(key,'A8.2 / A8.1',paired(groups['a8'],groups[STAGE]),flush=True)


if __name__=='__main__':
    if not __debug__ or platform.system()!='Darwin' or platform.machine()!='arm64':
        raise RuntimeError('Use Darwin ARM64 with assertions enabled')
    actions = {'cpu':cpu,'network':network,'application':todo.replay,'cost':todo.app.measure_cost,
               'builds':lambda:builds.collect(WORK/'builds.json',builds.CASES),'edits':edits}
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action',choices=list(actions))
    args = parser.parse_args()
    setup()
    WORK.mkdir(exist_ok=True,parents=True)
    SERVICE.mkdir(exist_ok=True,parents=True)
    actions[args.action]()
