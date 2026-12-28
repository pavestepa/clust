"""Measure checked V stages on both source modules with fixed PURO, S6 and U3 controls."""
import argparse
import csv
from hashlib import sha256
import json
from pathlib import Path
import platform
from statistics import median

from equivalent import program
from semantic import ARCHIVE, OUT, HERE, ROOT, build, cases, digest, emit, obj, measure, paired, sources

STAGES = ['v0','v1','v2','v3']
MODES = ['candidate','baseline-puro','frozen-s6-app','frozen-u3-app','rust','cpp','arm64']


def workloads(prefix):
    modes = [prefix+m if m in MODES[:4] else m for m in MODES]
    return {k:dict(v,modes=modes,rounds=(3 if v['rounds']==15 else 2)*len(modes))
            for k,v in cases().items()}


def load(name):
    return json.loads((OUT/(name+'.json')).read_text())


def verify_controls(data, source, prefix):
    if data['compiler']!=data['archived'] or data['sources']!=sources() or digest(OUT/'cases.bin')!=data['model']:
        raise ValueError('Stale PURO control, sources or oracle')
    if digest(source)!=data['equivalent_source' if prefix else 'source'] or (prefix and source.read_text()!=program()):
        raise ValueError('Stale application source')
    for key,v in data['fixtures'].items():
        if digest(OUT/(key+'.bin'))!=v['sha256']:
            raise ValueError(key+' fixture changed')
    for name,want in data['binaries'].items():
        if digest(OUT/name)!=want:
            raise ValueError(name+' control changed')


def prepare(compiler):
    pinned = json.loads((ARCHIVE/'universal/universal-checks.json').read_text())['compiler']
    if digest(compiler)!=pinned:
        raise ValueError('Expected the archived U3 release')
    for prefix in ('','alt-'):
        src = OUT/('equivalent.cl' if prefix else 'kernels.cl')
        data = load('equivalent-controls' if prefix else 'universal-controls')
        verify_controls(data,src,prefix)
        ir,log = emit(compiler,'u3',True,src)
        name = prefix+'frozen-u3-app'
        data['u3_compiler'] = pinned
        data['u3_ir'] = obj(name,ir)
        data['u3_plans'] = [s for s in log.splitlines() if s.startswith('SEM ')]
        if data['u3_ir']!=json.loads((ARCHIVE/'universal'/(prefix+'u3.json')).read_text())['build']['candidate_ir']:
            raise ValueError('Changed U3 module')
        build.verify(data,build.link_flags(),[name],{})
        (OUT/(prefix+'symbolic-controls.json')).write_text(json.dumps(data,indent=2)+'\n')


def summarize(path, prefix):
    data = json.loads(path.read_text())
    tests = workloads(prefix)
    if not data['complete'] or data['cases']!=tests or len(data['samples'])!=sum(v['rounds']*len(MODES) for v in tests.values()):
        raise ValueError('Incomplete series')
    with path.with_suffix('.csv').open('w',newline='') as f:
        writer = csv.writer(f,lineterminator='\n')
        writer.writerow(['case','mode','rounds','calls','median_us','candidate_ratio','low95','high95','process_mib'])
        for key,c in tests.items():
            group = [[s for s in data['samples'] if s['test']==key and s['mode']==m] for m in c['modes']]
            for name,rows in zip(MODES,group):
                if ([s['round'] for s in rows]!=list(range(1,c['rounds']+1)) or
                    sorted(s['position'] for s in rows)!=sorted(i%len(MODES) for i in range(c['rounds'])) or
                    any(s['ns']<=0 for s in rows)):
                    raise ValueError('Unbalanced '+key+' samples')
                time = round(median(s['ns'] for s in rows)/c['reps']/1000,5)
                rss = round(median(s['peak_rss_bytes'] for s in rows)/2**20,3)
                writer.writerow([key,name,len(rows),c['reps'],time,*paired(rows,group[0]),rss])
            print(path.stem,key,paired(group[1],group[0]),paired(group[3],group[0]),flush=True)


def run(compiler, stage, prefix):
    data = load(prefix+'symbolic-controls')
    src = OUT/('equivalent.cl' if prefix else 'kernels.cl')
    links = build.link_flags()
    verify_controls(data,src,prefix)
    for mode,name in ((None,'baseline-puro'),('s6','frozen-s6-app'),('u3','frozen-u3-app')):
        if sha256(emit(compiler,mode,source=src)[0]).hexdigest()!=digest(OUT/(prefix+name+'.ll')):
            raise ValueError('Changed control '+name)
    ir,log = emit(compiler,stage,True,src)
    plans = [s for s in log.splitlines() if s.startswith('SEM ')]
    if not all(s in plans for s in data['u3_plans'] if s.startswith(('SEM S','SEM U1','SEM U2','SEM U3'))):
        raise ValueError('Lost an existing plan')
    name = prefix+'candidate'
    data.update(candidate_ir=obj(name,ir),candidate=digest(compiler),stage=stage,
                plans=plans,script=digest(Path(__file__)),object_bytes=(OUT/(name+'.o')).stat().st_size)
    build.verify(data,links,[name],{})
    dest = OUT/(prefix+stage+'.json')
    measure.rotate(data,None,workloads(prefix),dest,False)
    summarize(dest,prefix)


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('stage',choices=['prepare',*STAGES])
    parser.add_argument('--compiler',type=Path,default=ROOT/'target/release/clust')
    parser.add_argument('--u3',type=Path,default=OUT/'frozen-u3')
    args = parser.parse_args()
    if not __debug__ or platform.system()!='Darwin' or platform.machine()!='arm64':
        parser.error('Use Darwin arm64 and enable assertions')
    if args.stage=='prepare':
        prepare(args.u3.resolve())
    else:
        for prefix in ('','alt-'):
            run(args.compiler.resolve(),args.stage,prefix)
