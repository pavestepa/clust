"""Time U stages on the original five inputs and controls, adding an independent S6."""
import argparse
import csv
import json
from pathlib import Path
import platform
from statistics import median

import semantic
from semantic import OUT, HERE, ROOT, build, cases, digest, emit, obj, measure, paired

MODES = ['candidate', 'baseline-puro', 'frozen-s6-app', 'rust', 'cpp', 'arm64']


def workloads():
    return {k:dict(v, modes=MODES, rounds=18 if v['rounds']==15 else 12)
            for k,v in cases().items()}


def reference(path):
    info = json.loads((OUT/'controls.json').read_text())
    ir,log = emit(path,'s6',True)
    if 'selected=udot256' not in log:
        raise ValueError('This comparison requires the S6 native dot product')
    info['s6_compiler'] = digest(path)
    info['s6_ir'] = obj('frozen-s6-app',ir)
    build.verify(info,build.link_flags(),['frozen-s6-app'],{})
    (OUT/'universal-controls.json').write_text(json.dumps(info,indent=2)+'\n')


def measure_stage(stage, compiler):
    info = json.loads((OUT/'universal-controls.json').read_text())
    links = build.link_flags()
    if (info['sources']!=semantic.sources() or digest(OUT/'kernels.cl')!=info['source'] or
        digest(OUT/'cases.bin')!=info['model'] or info['compiler']!=info['archived']):
        raise RuntimeError('Stale controls or inputs')
    for key,v in info['fixtures'].items():
        if digest(OUT/(key+'.bin'))!=v['sha256']:
            raise RuntimeError(key+' fixture changed')
    for mode,h in info['binaries'].items():
        if digest(OUT/mode)!=h:
            raise RuntimeError(mode+' binary changed')
    if emit(compiler)[0]!=(OUT/'baseline-puro.ll').read_bytes() or emit(compiler,'s6')[0]!=(OUT/'frozen-s6-app.ll').read_bytes():
        raise ValueError('The unconfigured compiler or historical S6 changed')
    ir,log = emit(compiler,stage,True)
    if stage=='u0' and ir!=(OUT/'frozen-s6-app.ll').read_bytes():
        raise ValueError('Moving discovery changed canonical IR')
    plans = [s for s in log.splitlines() if s.startswith('SEM ')]
    if not all(any(s.startswith('SEM '+tag+' ') for s in plans) for tag in ('U0','S1','S2','S3','S4','S6')):
        raise RuntimeError('Lost an expected plan')
    info.update(stage=stage,candidate=digest(compiler),candidate_ir=obj('candidate',ir),
                universal=digest(Path(__file__)),semantic=digest(HERE/'semantic.py'),plans=plans,
                object_bytes=(OUT/'candidate.o').stat().st_size)
    build.verify(info,links,['candidate'],{})
    dest = OUT/(stage+'.json')
    measure.rotate(info,None,workloads(),dest,False)
    summarize(dest)


def summarize(path):
    data = json.loads(path.read_text())
    if not data['complete'] or data['cases']!=workloads() or len(data['samples'])!=900:
        raise ValueError('Incomplete series')
    with path.with_suffix('.csv').open('w',newline='') as f:
        writer=csv.writer(f,lineterminator='\n')
        writer.writerow(['case','mode','rounds','calls','median_us','candidate_ratio','low95','high95','process_mib'])
        for key,case in workloads().items():
            times = []
            groups = {m:[s for s in data['samples'] if s['test']==key and s['mode']==m] for m in MODES}
            for m,rows in groups.items():
                if ([x['round'] for x in rows]!=list(range(1,case['rounds']+1)) or
                    sorted(x['position'] for x in rows)!=sorted(i%len(MODES) for i in range(case['rounds'])) or
                    any(x['ns']<=0 for x in rows)):
                    raise ValueError('Unbalanced samples')
                times.append(round(median(x['ns'] for x in rows)/case['reps']/1000,5))
                writer.writerow([key,m,len(rows),case['reps'],times[-1],*paired(rows,groups['candidate']),
                                 round(median(x['peak_rss_bytes'] for x in rows)/2**20,3)])
            print(key,*times,paired(groups['baseline-puro'],groups['candidate']),
                  paired(groups['frozen-s6-app'],groups['candidate']))


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('stage',choices=['prepare','u0','u1','u2','u3'])
    parser.add_argument('--compiler',type=Path,default=ROOT/'target/release/clust')
    parser.add_argument('--s6',type=Path,default=OUT/'frozen-s6')
    args=parser.parse_args()
    if not __debug__ or platform.system()!='Darwin' or platform.machine()!='arm64':
        parser.error('Use Darwin arm64 and enable assertions')
    if args.stage=='prepare':
        reference(args.s6.resolve())
    else:
        measure_stage(args.stage,args.compiler.resolve())
