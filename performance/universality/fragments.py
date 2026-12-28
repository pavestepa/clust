"""Measure A8.1 with the same drivers as A7 and a separate edited-source rotation."""
import argparse
import csv
import json
from pathlib import Path
import platform
import shutil
from statistics import median
import struct
import subprocess as sp
import tempfile

import advance
import corpus
import review
import review_builds as builds
from semantic import OUT, ROOT, HERE, NAMES, build, cases, digest, emit, measure, paired
import review_bench as todo
from service_bench import save

WORK = OUT/'fragments'
SERVICE = ROOT/'target/service/fragments'
ARCHIVE = HERE.parent/'results/2026-12-28/review'
COMPILER = review.COMPILER
RUNNER = Path(__file__)
EDIT_MODES = ['a8','a7','a6','puro','coli','rust','cpp','arm64']


def read(path):
    return json.loads(path.read_bytes())


def schedule(case, stage='a8'):
    assert stage == 'a8'
    if case == 'records':
        modes = ['records-a8','records-a7','records-a6',*todo.network.RECORDS]
        return 4*len(modes), modes
    modes = ['a8','a7','a6',*todo.network.HTTP]
    return 2*len(modes), modes


def setup():
    # Keep historical scripts and their checksums intact. Only extend the
    # rotations for this invocation. Each action runs in a fresh process.
    advance.STAGES = ['a4','a5','a6','a7','a8']
    builds.MODES = ['a8','a7','a6','f3','puro','coli','rust','cpp','arm64']
    builds.WORK = WORK
    todo.WORK = SERVICE
    todo.STAGES = ['a8','a7','a6','a5','a4']
    todo.RUN = [*todo.STAGES,'f3','f2','f1','a3','puro','coli','hyper','arm64']
    todo.schedule = schedule
    todo.setup_replay()
    todo.app.EMIT.append('a8')


def cpu():
    for prefix in ('','alt-'):
        old = read(ARCHIVE/(prefix+'a7.json'))['build']
        for k in ('a4','a5','a6'):
            assert digest(OUT/(prefix+k+'.json')) == digest(review.ARCHIVE/(prefix+k+'.json'))
        assert read(OUT/(prefix+'a7.json'))['build']['binaries']==old['binaries']
        advance.run(COMPILER,'a8',prefix)
        stem=prefix+'a8'
        data=read(OUT/(stem+'.json'))
        info=data['build']
        info.update(runner=digest(RUNNER),object=digest(OUT/(stem+'-app.o')))
        assert info['fixtures']==old['fixtures']
        assert all(info['binaries'][k]==v for k,v in old['binaries'].items())
        save(WORK/(stem+'.json'),data)
        shutil.copyfile(OUT/(stem+'.csv'),WORK/(stem+'.csv'))
        print(stem, 'same object as A7',info['object']==old['object'],flush=True)


def network():
    network = todo.network
    network.limit()
    # Build under the original path to avoid moving embedded file names.
    info, paths = network.build(COMPILER,'a8')
    ref = read(ARCHIVE/'a7-http.json')
    for prefix in ('','records-'):
        for old in ('a6','a7'):
            name = prefix+old
            paths[name] = network.WORK/'servers'/name
            info['binaries'][name] = digest(paths[name])
    assert all(info['binaries'][k]==v for k,v in ref['binaries'].items())
    info['runner'] = digest(RUNNER)
    network.WORK = SERVICE
    network.schedule = schedule
    network.summarize = todo.summarize
    network.collect(info,paths)


def edited_cases():
    # All CPU controls implement the same observable +1 edit. Keep the
    # old corpus untouched and write the independently checked new answers.
    path = WORK/'edited.bin'
    count = 0
    with path.open('wb') as f:
        # The semantic suite extends corpus.cases() with vector tails,
        # long weighted inputs and overlapping record predicates.
        raw = (OUT/'cases.bin').read_bytes()
        pos = 0
        while pos < len(raw):
            kind, size, expected = struct.unpack_from('<BIQ', raw, pos)
            pos += 13
            data = raw[pos:pos+size]
            pos += size
            assert len(data)==size and corpus.oracle(NAMES[kind],data)==expected
            f.write(struct.pack('<BIQ',kind,size,expected+1))
            f.write(data)
            count += 1
    assert count == 1040
    return path


def edited_plan():
    return {k:dict(v, modes=['edit-'+m for m in EDIT_MODES], rounds=3*len(EDIT_MODES))
            for k,v in cases().items() if k in NAMES}


def edited_driver(mode, inputs, links, oracle):
    lang = {'rust':'rs','cpp':'cpp','arm64':'s'}.get(mode,'cl')
    plans = {}
    objects = []
    with tempfile.TemporaryDirectory(dir=WORK) as tmp:
        for case in NAMES:
            source = Path(tmp)/(case+'.'+lang)
            source.write_text(builds.kernel(case,lang)[1])
            assert digest(source)==inputs[case][lang][1]
            obj = source.with_suffix('.o')
            builds.compile_one(mode, lang, False, source, obj, [])
            if mode in ('a7','a8'):
                ir, report = emit(COMPILER, mode, True, source)
                assert source.with_suffix('.ll').read_bytes()==ir
                plans[case]=[s for s in report.splitlines() if s.startswith(('SEM ','LIRA ','SEAL ','ARCO '))]
                if case in ('world','logs'):
                    assert ('SEAL A8 ' in report)==(mode=='a8'),(case,mode)
                    assert (('SEM S1 ' if case=='world' else 'SEM S2 ') in report)==(mode=='a8')
            objects.append('-Clink-arg='+str(obj))
        dest = OUT/('edit-'+mode)
        build.run(*build.RUST, '-Coverflow-checks=yes', *links, HERE/'driver.rs',
                  *objects, '-Clink-arg=-lc++','-o',dest)
        assert int(sp.check_output([dest,'verify',oracle],timeout=60))==1040
        print(mode,'edited results verified',flush=True)
        return digest(dest),plans


def edits():
    old = read(ARCHIVE/'a7.json')['build']
    inputs = read(ARCHIVE/'builds.json')['inputs']
    lib = 'target/release/libclust_runtime.rlib'
    assert digest(ROOT/lib)==old['sources'][lib]
    deps = sorted({str(p.parent) for p in (ROOT/'target/release/build').glob('*/*/out/*.rlib')
                   if p.name.startswith(('libbitflags-', 'liberrno-', 'liblibc-', 'librustix-'))})
    links = ['--extern','clust_runtime='+lib,'-Ldependency='+str(ROOT/'target/release'),
             *['-Ldependency='+p for p in deps]]
    oracle = edited_cases()
    info = dict(compiler=digest(COMPILER),runner=digest(RUNNER),inputs=inputs,
                binaries={},plans={},cases_per_build=1040,answers=digest(oracle),fixtures={})
    for case in NAMES:
        fixture = old['fixtures'][case]
        assert digest(OUT/(case+'.bin')) == fixture['sha256']
        info['fixtures'][case]=dict(fixture,expected=fixture['expected']+1)
    for mode in EDIT_MODES:
        binary,plans = edited_driver(mode,inputs,links,oracle)
        info['binaries']['edit-'+mode]=binary
        if plans:
            info['plans'][mode]=plans
    path = WORK/'edits.json'
    measure.rotate(info,None,edited_plan(),path,False)
    summarize_edits(path)


def summarize_edits(path):
    data = read(path)
    plan = edited_plan()
    assert data['complete'] and plan==data['cases']
    assert len(data['samples'])==sum(v['rounds']*len(EDIT_MODES) for v in plan.values())
    with path.with_suffix('.csv').open('w',newline='') as f:
        writer=csv.writer(f,lineterminator='\n')
        writer.writerow(['case','mode','rounds','calls','median_us','candidate_ratio','low95','high95','process_mib'])
        for key,case in plan.items():
            samples=[s for s in data['samples'] if s['test']==key]
            groups={m:[s for s in samples if s['mode']=='edit-'+m] for m in EDIT_MODES}
            for mode,rows in groups.items():
                assert [s['round'] for s in rows]==list(range(1,case['rounds']+1))
                assert sorted(s['position'] for s in rows)==sorted(list(range(len(groups)))*3)
                assert all(s['ns']>0 and s['peak_rss_bytes']>0 for s in rows)
                us=round(median(s['ns'] for s in rows)/case['reps']/1000,5)
                mib=round(median(s['peak_rss_bytes'] for s in rows)/2**20,3)
                writer.writerow([key,mode,len(rows),case['reps'],us,*paired(rows,groups['a8']),mib])
            print(key,'A8 / A7',paired(groups['a7'],groups['a8']),flush=True)


if __name__=='__main__':
    if not __debug__ or platform.system()!='Darwin' or platform.machine()!='arm64':
        raise RuntimeError('Use Darwin ARM64 with assertions enabled')
    actions = {'cpu':cpu,'network':network,'application':todo.replay,'cost':todo.app.measure_cost,
               'builds':lambda:builds.collect(WORK/'builds.json',builds.CASES),'edits':edits}
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action',choices=list(actions))
    args=parser.parse_args()
    setup()
    WORK.mkdir(exist_ok=True,parents=True)
    SERVICE.mkdir(exist_ok=True,parents=True)
    actions[args.action]()
