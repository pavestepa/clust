"""Verify stage outputs, replay ordinary sources and measure individual decisions."""
import argparse
import ctypes
from hashlib import sha256
import json
import os
from pathlib import Path
import random
import re
from statistics import median
import subprocess as sp
import tempfile
import time

from architecture import STAGES, REFERENCES, controls, module
from semantic import ARCHIVE, OUT, HERE, ROOT, build, cases, digest, emit, obj, measure, paired
from semantic_controls import failure_probe, instructions
from symbolic import load

PROGRAM = HERE/'planning.cl'
PROBE = HERE/'architecture_probe.c'
MODES = ['v3', *STAGES]


def save(name, value):
    (OUT/('architecture-'+name+'.json')).write_text(json.dumps(value,indent=2)+'\n')


def check_applications(compiler):
    result = {}
    for prefix in ('','alt-'):
        controls(compiler,prefix)
        for stage in STAGES:
            data = load(prefix+stage)
            assert data['complete'] and len(data['samples'])==1600
            ir,log = emit(compiler,stage,True,module(prefix))
            key = sha256(ir).hexdigest()
            assert key==data['build']['candidate_ir']
            assert log.count('SEAL A2 m0::kv ')==(4 if stage in ('a2','a3') else 0)
            result[prefix+stage] = key
    return result


def readers(compiler):
    """Check observable results across loop, ownership and accumulator boundaries."""
    report = {}
    for stage in MODES:
        ir,log = emit(compiler,stage,True,PROGRAM)
        plans = [s for s in log.splitlines() if s.startswith(('LIRA ','SEAL ','ARCO ','SEM V'))]
        assert log.count('SEAL A1 m0::window ')==(2 if stage in STAGES[1:] else 0)
        assert log.count('SEAL A2 m0::gather ')==int(stage in STAGES[2:])
        assert log.count('ARCO A3 ')==int(stage=='a3')
        name = 'planning-'+stage
        key = obj(name,ir)
        image = OUT/(name+'.dylib')
        build.run('clang','-dynamiclib',OUT/(name+'.o'),'-o',image)
        study = ctypes.CDLL(str(image)).study
        study.argtypes = [ctypes.c_char_p,ctypes.c_size_t]
        study.restype = ctypes.c_uint64
        rng = random.Random(6031)
        checks = 0
        for n in [*range(257),511,512,513,1023,1024,1025,65535,65536,65537,65538,131073]:
            for data in (bytes(n),b'\xff'*n,rng.randbytes(n)):
                end = 3+max(0,(n-3)//2)*2
                expected = (sum(data[3:end])+7*sum(data))*257+2*n
                assert study(data,n)==expected, (stage,n)
                checks += 1
        report[stage] = dict(ir=key,plans=plans,checks=checks)
        print(stage,checks,'independent results',flush=True)
    assert report['v3']['ir']==report['a0']['ir']
    return report


def faults(compiler):
    source = OUT/'planning-fault.cl'
    source.write_text(PROGRAM.read_text().replace('fn study(', 'fn updates('))
    traces = {}
    for stage in ('v3','a3'):
        ir,_ = emit(compiler,stage,source=source)
        traces[stage] = failure_probe(ir.decode(),'updates')
    assert traces['v3']==traces['a3']
    return traces['a3']


def parity(compiler):
    archive = ARCHIVE/'symbolic/symbolic-parity.json'
    old = json.loads(archive.read_text())['inputs']
    changes = {stage:[] for stage in STAGES}
    programs = {}
    env = {k:v for k,v in os.environ.items() if not k.startswith('CLUST_')}
    env.update(CLUST_CARGO='/missing',CLUST_RUSTC='/missing')
    for name,row in old.items():
        assert digest(ROOT/name)==row['source']
        programs[name] = {}
        for stage in ['default','v3',*STAGES]:
            settings = env if stage=='default' else dict(env,CLUST_SEMANTIC=stage)
            p = sp.run([compiler,'emit-llvm',name,'--release','--overflow-checks=on'],
                       capture_output=True,timeout=60,cwd=ROOT,env=settings)
            assert p.returncode==row['baseline']['status'],(name,stage,p.stderr[:300])
            assert sha256(p.stderr).hexdigest()==row['baseline']['diagnostics'], (name,stage)
            key = sha256(p.stdout).hexdigest()
            if stage=='default':
                assert key==row['baseline']['ir']
            elif stage in ('v3','a0'):
                assert key==row['v3']['ir']
            elif key!=row['v3']['ir']:
                assert p.returncode==0
                changes[stage].append(name)
            programs[name][stage] = key
    print(len(old),'inputs, changed vs V3',changes,flush=True)
    save('parity',dict(inventory=digest(archive),compiler=digest(compiler),changes=changes,
                       rejected=sum(r['baseline']['status']!=0 for r in old.values()),programs=programs))


def diagnostic(compiler):
    info = dict(compiler=digest(compiler),script=digest(Path(__file__)),applications=check_applications(compiler),
                source=digest(PROGRAM),readers=readers(compiler),faults=faults(compiler),assembly={})
    for prefix in ('','alt-'):
        old,new = prefix+REFERENCES['v3'],prefix+'a3-app'
        for name in (old,new):
            assert digest(OUT/(name+'.ll'))==(
                info['applications'][prefix+'a3'] if name==new else load(prefix+'a3')['build']['v3_ir'])
        info['assembly'][prefix+'a3'] = instructions(old+'.s',new+'.s','a3')
    save('checks',info)
    parity(compiler)


def repeat():
    # Keep the original application binaries. Avoid linking a fresh layout.
    info = load('a3')['build']
    modes = ['a3-app',REFERENCES['v3']]
    for name in modes:
        assert digest(OUT/name)==info['binaries'][name]
    tests = {k:dict(cases()[k],modes=modes,rounds=30) for k in ('kv','kv-large','mq','graph')}
    measure.rotate(info,None,tests,OUT/'architecture-repeat.json',False)
    data = load('architecture-repeat')
    assert data['complete'] and len(data['samples'])==240
    for test in tests:
        group = [[s for s in data['samples'] if s['test']==test and s['mode']==m] for m in modes]
        print('repeat',test,paired(group[1],group[0]),flush=True)


def expose_words(stage, report):
    # Expose only the linkage and name of the one proven word reduction.
    # Require the actual private signature and descriptor before binding C.
    src = OUT/('planning-'+stage+'.ll')
    assert digest(src)==report['readers'][stage]['ir']
    ir = src.read_text()
    signature = r'^define internal i64 (@clust\.f\d+)\(ptr noalias %fault, ptr readonly %a0\) \{(.*?)^\}'
    bodies = re.findall(signature,ir,re.M|re.S)
    names = [name for name,body in bodies if '%typed.lp = getelementptr { ptr, i64, i64 }' in body
             and '%typed.ptr = getelementptr i16' in body]
    assert len(names)==1
    symbol = names[0]
    ir = ir.replace('define internal i64 '+symbol+'(', 'define i64 '+symbol+'(',1)
    ir = ir.replace(symbol+'(', '@reduce_words(')
    name = 'reduce-'+stage
    key = obj(name,ir.encode())
    image = OUT/(name+'.dylib')
    build.run('clang','-O3','-mcpu=native','-dynamiclib',PROBE,OUT/(name+'.o'),'-o',image)
    reader = ctypes.CDLL(str(image)).repeat_words
    reader.argtypes = [ctypes.c_void_p,ctypes.c_size_t,ctypes.c_size_t]
    reader.restype = ctypes.c_uint64
    return reader,dict(ir=key,assembly=digest(OUT/(name+'.s')),object_bytes=(OUT/(name+'.o')).stat().st_size)


def costs():
    report = load('architecture-checks')
    modes = ['a2','a3']
    inputs = {}
    readers = {}
    modules = {}
    for key in modes:
        readers[key],modules[key] = expose_words(key,report)
    for n in (0,1,7,15,16,17,31,32,63,64,257,4097,65536,65537,65538,131073):
        reps = min(262144,max(32,4194304//max(1,n)))
        words = (ctypes.c_uint16*n)(*([65535]*n))
        expected = n*65535*reps
        times = {key:[] for key in modes}
        for r in range(25):
            for position,key in enumerate(modes if r%2 else modes[::-1]):
                start = time.monotonic_ns()
                got = readers[key](words,n,reps)
                ns = time.monotonic_ns()-start
                assert got==expected,(n,key,got,expected)
                if r:
                    times[key].append(dict(round=r,position=position,ns=ns))
        inputs[n] = dict(reps=reps,expected=expected,observations=times,ratio=paired(times['a2'],times['a3']),
                         ns={k:round(median(s['ns'] for s in v)/reps,4) for k,v in times.items()})
        print(n,inputs[n]['ratio'],flush=True)
    save('cost',dict(probe=digest(PROBE),source=digest(PROGRAM),modules=modules,sizes=inputs))


def compile_once(compiler,stage,source,destination=None):
    env = {k:v for k,v in os.environ.items() if not k.startswith('CLUST_')}
    env.update(CLUST_CARGO='/missing',CLUST_RUSTC='/missing')
    if stage!='default':
        env['CLUST_SEMANTIC'] = stage
    cmd = [compiler,'emit-llvm',source,'--release','--overflow-checks=on']
    with (destination.open('w+b') if destination else tempfile.TemporaryFile(dir=OUT)) as f:
        start = time.monotonic_ns()
        with sp.Popen(cmd,stdout=f,cwd=ROOT,env=env) as child:
            _,status,usage = os.wait4(child.pid,0)
            elapsed = time.monotonic_ns()-start
            child.returncode = os.waitstatus_to_exitcode(status)
            if child.returncode:
                raise sp.CalledProcessError(child.returncode,cmd)
        assert f.tell()>0
        size = f.tell()
        f.seek(0)
        h = sha256()
        for chunk in iter(lambda:f.read(1<<20),b''):
            h.update(chunk)
    return dict(ns=elapsed,rss_bytes=usage.ru_maxrss,ir_bytes=size,ir=h.hexdigest())


def compile_cost(compiler):
    data = controls(compiler,'')
    frozen = {'baseline':('baseline','default',data['compiler']),
              'previous':('frozen-v3','v3',data['v3_compiler'])}
    modes = [*frozen,'default',*MODES]
    samples = {m:[] for m in modes}
    for r in range(2*len(modes)+1):
        for pos,m in enumerate(modes[r%len(modes):]+modes[:r%len(modes)]):
            binary,stage = compiler,m
            if m in frozen:
                name,stage,key = frozen[m]
                binary = OUT/name
                assert digest(binary)==key
            sample = compile_once(binary,stage,module(''))
            want = load(stage)['build']['candidate_ir'] if stage in STAGES else digest(OUT/(REFERENCES[stage]+'.ll'))
            assert sample['ir']==want
            if r:
                samples[m].append(dict(sample,round=r,position=pos))
    summary = {}
    for key,rows in samples.items():
        summary[key] = dict(ms=round(median(t['ns'] for t in rows)/1e6,3),
                            mib=round(median(t['rss_bytes'] for t in rows)/2**20,3),
                            against_default=paired(samples['default'],rows))
        print(key,summary[key],flush=True)
    save('compile',dict(compiler=digest(compiler),frozen=frozen,source=digest(module('')),
                        observations=samples,summary=summary))


def bootstrap(compiler):
    work = OUT/'architecture'
    src = work/'src'
    build.run('python3','-B',ROOT/'compiler/bundle.py','--check','--stage',src)
    files = sorted(src.glob('*.cl'))
    inventory = ''.join(p.name+' '+digest(p)+'\n' for p in files)
    data = dict(compiler=digest(compiler),source=sha256(inventory.encode()).hexdigest(),
                files=len(files),samples={})
    ir = work/'self.ll'
    for m in ['default',*MODES]:
        row = compile_once(compiler,m,src/'driver.cl',ir if m=='a3' else None)
        data['samples'][m] = row
        print(m,round(row['ns']/1e9,3),round(row['rss_bytes']/2**20,1),row['ir'][:12],flush=True)
    assert data['samples']['v3']['ir']==data['samples']['a0']['ir']
    binary = work/'self'
    build.run('clang','-Wno-override-module','-O0','-c',ir,'-o',work/'self.o')
    build.run('clang','-O2',ROOT/'compiler/io.c',work/'self.o','-o',binary)
    data['rebuilt'] = digest(binary)
    data['applications'] = check_applications(binary)
    data['study'] = {}
    checked = load('architecture-checks')
    for stage in MODES:
        generated,_ = emit(binary,stage,source=PROGRAM)
        data['study'][stage] = sha256(generated).hexdigest()
        assert data['study'][stage]==checked['readers'][stage]['ir']
    save('self',data)
    again = compile_once(binary,'a3',src/'driver.cl')
    assert again['ir']==data['samples']['a3']['ir']
    data['fixed_point'] = dict(ir=again['ir'],ir_bytes=again['ir_bytes'])
    save('self',data)
    print('Rebuilt compiler reproduced the full A3 module',again['ir'],flush=True)


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action',choices=['check','time','bootstrap'])
    parser.add_argument('--compiler',type=Path,default=ROOT/'target/release/clust')
    args = parser.parse_args()
    if not __debug__:
        parser.error('Enable assertions')
    if args.action=='check':
        diagnostic(args.compiler.resolve())
    if args.action=='time':
        repeat()
        costs()
        compile_cost(args.compiler.resolve())
    if args.action=='bootstrap':
        bootstrap(args.compiler.resolve())
