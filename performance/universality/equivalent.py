"""Re-run the same public contracts with independent high-level arrangements."""
import argparse
import json
from pathlib import Path
import platform

from universal import MODES, workloads, summarize
from semantic import OUT, HERE, ROOT, build, digest, emit, obj, measure, sources


def program():
    original = (OUT/'kernels.cl').read_text()
    alternate = (HERE/'equivalent.cl').read_text()
    marker = 'pub extern "C" fn world('
    start = original.index('fn deliver(')
    tail = original.index('pub extern "C" fn mq(')
    prefix = original[:start]+alternate[:alternate.index(marker)]
    middle = original[tail:original.index(marker)].replace('return contains_error(row);','return is_match(row);')
    return prefix+middle+alternate[alternate.index(marker):]+'\n'+original[original.index('fn word('):]


def prepare(s6, baseline):
    data = json.loads((OUT/'universal-controls.json').read_text())
    if data['compiler']!=digest(baseline) or data['s6_compiler']!=digest(s6):
        raise ValueError('Different compiler versions')
    path = OUT/'equivalent.cl'
    path.write_text(program())
    data['equivalent_source'] = digest(path)
    data['equivalent_inputs'] = digest(HERE/'equivalent.cl')
    data['binaries'] = {k:v for k,v in data['binaries'].items() if k in ('rust','cpp','arm64')}
    controls = []
    for compiler,stage,mode in ((baseline,None,'baseline-puro'),(s6,'s6','frozen-s6-app')):
        ir,log = emit(compiler,stage,True,path)
        name = 'alt-'+mode
        controls.append(name)
        data[name] = dict(ir=obj(name,ir),plans=[l for l in log.splitlines() if l.startswith('SEM S')])
    build.verify(data,build.link_flags(),controls,{})
    (OUT/'equivalent-controls.json').write_text(json.dumps(data,indent=2)+'\n')


def run(stage, compiler):
    data = json.loads((OUT/'equivalent-controls.json').read_text())
    src = OUT/'equivalent.cl'
    links = build.link_flags()
    if (digest(src)!=data['equivalent_source'] or src.read_text()!=program() or data['sources']!=sources()
        or digest(OUT/'cases.bin')!=data['model'] or digest(HERE/'equivalent.cl')!=data['equivalent_inputs']):
        raise ValueError('Stale alternate program, controls or oracle')
    for key,v in data['fixtures'].items():
        if digest(OUT/(key+'.bin'))!=v['sha256']:
            raise ValueError(key)
    for name,want in data['binaries'].items():
        if digest(OUT/name)!=want:
            raise ValueError(name)
    ir,log = emit(compiler,stage,True,src)
    if emit(compiler)[0]!=(OUT/'baseline-puro.ll').read_bytes() or emit(compiler,'s6',source=src)[0]!=(OUT/'alt-frozen-s6-app.ll').read_bytes():
        raise ValueError('Unexpected default or S6 module')
    plans = [line for line in log.splitlines() if line.startswith('SEM ')]
    for i,tag in enumerate(['SEM U0 provisional','SEM U1 m0::measure','SEM U2 m0::world','SEM U3 m0::logs']):
        if any(s.startswith(tag) for s in plans)!=(int(stage[1])>=i):
            raise ValueError('Unexpected coverage for '+tag)
    data.update(candidate_ir=obj('alt-candidate',ir),candidate=digest(compiler),stage=stage,
                plans=plans,script=digest(Path(__file__)),object_bytes=(OUT/'alt-candidate.o').stat().st_size)
    build.verify(data,links,['alt-candidate'],{})
    dest = OUT/('alt-'+stage+'.json')
    names = {m:('alt-'+m if m in MODES[:3] else m) for m in MODES}
    tests = {k:dict(v,modes=list(names.values())) for k,v in workloads().items()}
    measure.rotate(data,None,tests,dest,False)
    # Normalize role names for the common summary, retaining the exact
    # alternate executable names and hashes under build.executables.
    result = json.loads(dest.read_text())
    result['build']['executables'] = names
    result['cases'] = workloads()
    for s in result['samples']:
        s['mode'] = s['mode'].removeprefix('alt-')
    dest.write_text(json.dumps(result,separators=(',',':'))+'\n')
    summarize(dest)


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('stage',choices=['prepare','u0','u1','u2','u3'])
    parser.add_argument('--compiler',type=Path,default=ROOT/'target/release/clust')
    parser.add_argument('--baseline',type=Path,default=OUT/'baseline')
    parser.add_argument('--s6',type=Path,default=OUT/'frozen-s6')
    args=parser.parse_args()
    if not __debug__ or platform.system()!='Darwin' or platform.machine()!='arm64':
        parser.error('Use Darwin arm64 and enable assertions')
    if args.stage=='prepare':
        prepare(args.s6.resolve(),args.baseline.resolve())
    else:
        run(args.stage,args.compiler.resolve())
