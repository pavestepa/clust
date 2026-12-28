"""Measure LIRA, SEAL and ARCO against the frozen checked compiler series."""
import argparse
import csv
from hashlib import sha256
import json
from pathlib import Path
import platform
from statistics import median

from semantic import ARCHIVE, OUT, HERE, ROOT, build, cases, digest, emit, obj, measure, paired
from symbolic import MODES, load, verify_controls

STAGES = ['a0', 'a1', 'a2', 'a3']
ROLES = [*MODES[:4], 'frozen-v3-app', *MODES[4:]]
REFERENCES = dict(zip(['default', 's6', 'u3', 'v3'], ROLES[1:5]))


def module(prefix):
    return OUT/('equivalent.cl' if prefix else 'kernels.cl')


def prepare(compiler):
    pinned = json.loads((ARCHIVE/'symbolic/symbolic-checks.json').read_text())['compiler']
    if digest(compiler)!=pinned:
        raise ValueError('Expected the V3 release used for the symbolic checks')
    for prefix in ('', 'alt-'):
        data = load(prefix+'symbolic-controls')
        source = module(prefix)
        verify_controls(data,source,prefix)
        ir,_ = emit(compiler,'v3',source=source)
        name = prefix+REFERENCES['v3']
        data.update(v3_compiler=pinned,v3_ir=obj(name,ir))
        if data['v3_ir']!=json.loads((ARCHIVE/'symbolic'/(prefix+'v3.json')).read_text())['build']['candidate_ir']:
            raise ValueError('Different V3 application IR')
        build.verify(data,build.link_flags(),[name],{})
        (OUT/(prefix+'architecture-controls.json')).write_text(json.dumps(data,indent=2)+'\n')


def workloads(stage,prefix):
    names = [prefix+stage+'-app',*[prefix+m for m in REFERENCES.values()],*ROLES[5:]]
    return {k:dict(v,modes=names,rounds=(3 if v['rounds']==15 else 2)*len(names))
            for k,v in cases().items()}


def summarize(path,prefix):
    data = json.loads(path.read_text())
    plan = workloads(data['build']['stage'],prefix)
    if not data['complete'] or data['cases']!=plan or len(data['samples'])!=sum(
            c['rounds']*len(ROLES) for c in plan.values()):
        raise ValueError('Incomplete series')
    with path.with_suffix('.csv').open('w',newline='') as f:
        writer = csv.writer(f,lineterminator='\n')
        writer.writerow(['case','mode','rounds','calls','median_us','candidate_ratio','low95','high95','process_mib'])
        for key,c in plan.items():
            groups = [[s for s in data['samples'] if s['test']==key and s['mode']==m] for m in c['modes']]
            for name,rows in zip(ROLES,groups):
                if ([s['round'] for s in rows]!=list(range(1,c['rounds']+1)) or
                    sorted(s['position'] for s in rows)!=sorted(i%len(ROLES) for i in range(c['rounds'])) or
                    any(s['ns']<=0 for s in rows)):
                    raise ValueError('Unbalanced '+key+' samples')
                us = round(median(s['ns'] for s in rows)/c['reps']/1000,5)
                mib = round(median(s['peak_rss_bytes'] for s in rows)/2**20,3)
                writer.writerow([key,name,len(rows),c['reps'],us,*paired(rows,groups[0]),mib])
            print(path.stem,key,paired(groups[1],groups[0]),paired(groups[4],groups[0]),flush=True)


def controls(compiler,prefix):
    data = load(prefix+'architecture-controls')
    source = module(prefix)
    verify_controls(data,source,prefix)
    for mode,name in REFERENCES.items():
        ir,_ = emit(compiler,None if mode=='default' else mode,source=source)
        if sha256(ir).hexdigest()!=digest(OUT/(prefix+name+'.ll')):
            raise ValueError('Changed historical application '+mode)
    return data


def run(compiler,stage,prefix):
    links = build.link_flags()
    data = controls(compiler,prefix)
    ir,log = emit(compiler,stage,True,module(prefix))
    plans = [s for s in log.splitlines() if s.startswith(('SEM ','LIRA ','SEAL ','ARCO '))]
    if not all(any(s.startswith(key) for s in plans) for key in ('LIRA ','SEAL ','ARCO ')):
        raise ValueError('Missing phase report')
    if not all(s in plans for s in data['u3_plans'] if s.startswith(('SEM S','SEM U1','SEM U2','SEM U3'))):
        raise ValueError('Lost an existing plan')
    name = prefix+stage+'-app'
    data.update(candidate_ir=obj(name,ir),candidate=digest(compiler),stage=stage,
                plans=plans,script=digest(Path(__file__)),object_bytes=(OUT/(name+'.o')).stat().st_size)
    if stage=='a0' and data['candidate_ir']!=data['v3_ir']:
        raise ValueError('A0 changed V3 output')
    build.verify(data,links,[name],{})
    dest = OUT/(prefix+stage+'.json')
    measure.rotate(data,None,workloads(stage,prefix),dest,False)
    summarize(dest,prefix)


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('stage',choices=['prepare',*STAGES])
    parser.add_argument('--compiler',type=Path,default=ROOT/'target/release/clust')
    parser.add_argument('--v3',type=Path,default=OUT/'frozen-v3')
    args = parser.parse_args()
    if not __debug__ or platform.system()!='Darwin' or platform.machine()!='arm64':
        parser.error('Use Darwin arm64 and enable assertions')
    if args.stage=='prepare':
        prepare(args.v3.resolve())
    else:
        for form in ('','alt-'):
            run(args.compiler.resolve(),args.stage,form)
