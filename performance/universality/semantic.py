"""Measure cumulative semantic plans against the frozen checked PURO and three native controls."""
import argparse
import csv
import json
import os
from pathlib import Path
import platform
import random
from statistics import median
import struct
import subprocess as sp

import build
import corpus
from corpus import HERE, NAMES, ROOT, digest, oracle
import measure
from report import paired

OUT = ROOT / 'target/semantic'
ARCHIVE = HERE.parent / 'results/2026-12-26'
CONTROLS = ['baseline-puro', 'rust', 'cpp', 'arm64']
MODES = ['candidate', *CONTROLS]
build.OUT = measure.OUT = corpus.OUT = OUT


def emit(executable, stage=None, explain=False, source=None, models=None):
    env = {k:v for k,v in os.environ.items() if not k.startswith('CLUST_')}
    env.update(CLUST_CARGO='/missing', CLUST_RUSTC='/missing')
    if models is not None:
        env['CLUST_PURO_MODELS'] = str(models)
    if stage:
        env['CLUST_SEMANTIC'] = stage
    if explain:
        env['CLUST_PURO_EXPLAIN'] = '1'
    p = sp.run([executable, 'emit-llvm', source or OUT/'kernels.cl', '--release',
                '--overflow-checks=on'], stdout=sp.PIPE, stderr=sp.PIPE, env=env, timeout=90)
    if p.returncode or b'emission fallback' in p.stderr or b'PURO rejected physical' in p.stderr:
        raise RuntimeError(p.stderr.decode()[-1500:])
    return p.stdout, p.stderr.decode()


def obj(name, ir):
    f = OUT / (name+'.ll')
    f.write_bytes(ir)
    build.run(*build.CLANG, f, '-o', OUT/(name+'.o'))
    build.run(*build.CLANG[:-1], '-S', f, '-o', OUT/(name+'.s'))
    return digest(f)


def add_cases():
    count = corpus.verify_file()
    rng = random.Random(4321)
    with (OUT/'cases.bin').open('ab') as f:
        def add(kind, data, expected):
            f.write(struct.pack('<BIQ', NAMES.index(kind), len(data), expected))
            f.write(data)
        for n in list(range(69)) + [127,128,129,255,256,257,511,512,513,4097,131073]:
            for data in (rng.randbytes(2*n+n%2), b'\xff'*n + bytes(n)):
                pos = bytearray(data[:n])
                vel = data[n:n+n]
                for _ in range(32):
                    for i,v in enumerate(vel):
                        pos[i] = (pos[i]+v) & 255
                add('world', data, sum((i+1)*v for i,v in enumerate(pos)))
                count += 1
        for n in range(96):
            for raw in [b'E'*n + b'RRORERROR\nERR\nOR\nERROR', b'\n'*n+b'ERROR\nERROR\nERR']:
                add('logs', raw, oracle('logs',raw))
                count += 1
    return count


def sources():
    files = [HERE/name for name in ('reference.cpp','reference.rs','kernels.s','driver.rs',
                                     'corpus.py','build.py','measure.py','report.py','kernels.cl')]
    files.extend([HERE.parent/'logquery/main.cl',ROOT/'target/release/libclust_runtime.rlib'])
    return {str(p.relative_to(ROOT)):digest(p) for p in files}


def prepare(baseline, models=None):
    OUT.mkdir(exist_ok=True,parents=True)
    links = build.link_flags()
    fixtures, graph = corpus.prepare(ARCHIVE/'puro-trials')
    ref = json.loads((ARCHIVE/'puro-default/trial-default.json').read_text())['build']
    if any(v!=ref['fixtures'][k] for k,v in fixtures.items()):
        raise RuntimeError('The canonical inputs have changed')
    rng = random.Random(57491)
    def extra(key,k,data):
        path = OUT/(key+'.bin')
        path.write_bytes(data)
        fixtures[key] = dict(bytes=len(data),sha256=digest(path),expected=oracle(k,data))
    for n in (7,255):
        extra('mq-'+str(n),'mq',b''.join(bytes([i,n])+rng.randbytes(n) for i in range(256)))
    extra('world-tail','world',rng.randbytes(2*131073))
    extra('kv-large','kv',rng.randbytes(65536*4))
    extra('logs-noise','logs',(OUT/'logs.bin').read_bytes().replace(b'e',b'E'))
    log = (HERE.parent/'logquery/main.cl').read_text()
    shared = log[log.index('fn locate('):log.index('// A value above')]
    (OUT/'kernels.cl').write_text((HERE/'kernels.cl').read_text().replace('// LOGQUERY_FUNCTIONS', shared))
    ir, explain = emit(baseline,explain=True,models=models)
    if not all(' T'+str(i)+' ' in explain for i in range(1,5)) or ' T5 ' in explain:
        raise RuntimeError('Expected the checked PURO T1-T4 default')
    info = dict(cases_per_build=add_cases(), fixtures=fixtures, graph=graph, binaries={},
                sources=sources(), compiler=digest(baseline), archived=ref['compiler'],
                source=digest(OUT/'kernels.cl'), model=digest(OUT/'cases.bin'),
                ir=obj('baseline-puro',ir), clang=sp.check_output(['clang','--version'],text=True).splitlines()[0],
                rust=sp.check_output(['rustc','-V'],text=True).strip())
    build.run(*build.RUST, '-Coverflow-checks=yes', '--crate-type=lib','--emit=obj',
              HERE/'reference.rs', '-o', OUT/'rust.o')
    build.run('clang++','-std=c++20',*build.CLANG[1:],HERE/'reference.cpp','-o',OUT/'cpp.o')
    build.run('clang','-c','-arch','arm64',HERE/'kernels.s','-o',OUT/'arm64.o')
    build.verify(info,links,CONTROLS,{})
    (OUT/'controls.json').write_text(json.dumps(info,indent=2)+'\n')


def cases():
    cases = {}
    counts = dict(kv=24576,mq=16384,logs=32,world=256,graph=2048)
    for key,reps in [*counts.items(), ('mq-7',16384),('mq-255',8192),('world-tail',256),
                     ('kv-large',128),('logs-noise',8)]:
        cases[key] = dict(kernel=key.split('-')[0],fixture=key,reps=reps,op='cpu',
                          modes=MODES,rounds=15 if key in counts else 10)
    return cases


def incremental(compiler, stage):
    """Isolate S5 without changing the historical workload or any of its controls."""
    source = HERE/'incremental.cl'
    driver = HERE/'incremental.rs'
    fixture = OUT/'updates.bin'
    fixture.write_bytes(random.Random(5481).randbytes(3*1024+2))
    builds = {}
    for mode in ('s4', stage):
        ir,reason = emit(compiler, mode, True, source)
        plans = [s for s in reason.splitlines() if s.startswith('SEM S5 ')]
        if bool(plans) != (mode==stage):
            raise RuntimeError('Unexpected incremental plan')
        name = 'updates-'+mode
        key = obj(name, ir)
        build.run(*build.RUST, '-Coverflow-checks=yes', driver,
                  '-Clink-arg='+str(OUT/(name+'.o')), '-o', OUT/name)
        build.run(OUT/name, fixture, '0', timeout=30)
        builds[mode] = dict(ir=key, binary=digest(OUT/name), plans=plans,
                            reps=64 if mode=='s4' else 8192, samples=[])
    for r in range(13):
        for mode in (list(builds) if r%2 else reversed(builds)):
            b = builds[mode]
            ns = int(sp.check_output([OUT/('updates-'+mode), fixture, str(b['reps'])], timeout=30))
            if r:
                b['samples'].append(ns)
    for mode,b in builds.items():
        b['median_us'] = round(median(b['samples'])/b['reps']/1000,5)
        print('updates',mode,b['median_us'],flush=True)
    return dict(source=digest(source), driver=digest(driver), fixture=digest(fixture), builds=builds)


def run(stage, compiler):
    info = json.loads((OUT/'controls.json').read_text())
    links = build.link_flags()
    if info['sources']!=sources() or digest(OUT/'kernels.cl')!=info['source'] or digest(OUT/'cases.bin')!=info['model']:
        raise RuntimeError('Rebuild stale controls and inputs')
    for key,v in info['fixtures'].items():
        if digest(OUT/(key+'.bin'))!=v['sha256']:
            raise RuntimeError(key+' fixture changed')
    for mode,h in info['binaries'].items():
        if digest(OUT/mode)!=h:
            raise RuntimeError(mode+' binary changed')
    reference,_ = emit(compiler)
    if reference!=(OUT/'baseline-puro.ll').read_bytes() or digest(OUT/'baseline-puro.ll')!=info['ir']:
        raise RuntimeError('Unconfigured compiler differs from frozen PURO')
    ir,explain = emit(compiler,stage,True)
    if stage=='s0' and reference!=ir:
        raise RuntimeError('S0 changed the program')
    plans = [s for s in explain.splitlines() if s.startswith('SEM ')]
    if not all(any('SEM S0 m0::'+k+' ' in s for s in plans) for k in NAMES):
        raise RuntimeError('Missing semantic summaries')
    if stage in ('s5', 's6'):
        info['incremental'] = incremental(compiler, stage)
    if stage!='s5' and not any(s.startswith('SEM '+stage.upper()+' ') for s in plans):
        raise RuntimeError('Requested stage was not exercised')
    (OUT/(stage+'.txt')).write_text(explain)
    info.update(stage=stage,candidate=digest(compiler),candidate_ir=obj('candidate',ir),
                semantic=digest(Path(__file__)),plans=plans,object_bytes=(OUT/'candidate.o').stat().st_size)
    build.verify(info,links,['candidate'],{})
    dest = OUT/(stage+'.json')
    measure.rotate(info,None,cases(),dest,False)
    summarize(dest)


def summarize(path):
    d = json.loads(path.read_text())
    if not d['complete'] or d['cases']!=cases() or len(d['samples'])!=sum(c['rounds']*len(MODES) for c in cases().values()):
        raise ValueError('Incomplete series')
    with path.with_suffix('.csv').open('w',newline='') as f:
        writer=csv.writer(f,lineterminator='\n')
        writer.writerow(['case','mode','rounds','calls','median_us','candidate_ratio','low95','high95','process_mib'])
        for key,case in cases().items():
            times=[]
            groups={m:[x for x in d['samples'] if x['test']==key and x['mode']==m] for m in MODES}
            for m,rows in groups.items():
                if ([x['round'] for x in rows]!=list(range(1,case['rounds']+1)) or
                    sorted(x['position'] for x in rows)!=sorted(i%len(MODES) for i in range(case['rounds'])) or
                    any(x['ns']<=0 for x in rows)):
                    raise ValueError('Unbalanced samples')
                times.append(round(median(x['ns'] for x in rows)/case['reps']/1000,5))
                writer.writerow([key,m,len(rows),case['reps'],times[-1],*paired(rows,groups['candidate']),
                                 round(median(x['peak_rss_bytes'] for x in rows)/2**20,3)])
            print(key,*times,paired(groups['baseline-puro'],groups['candidate']))


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('stage', choices=['prepare',*[f's{i}' for i in range(7)]])
    parser.add_argument('--compiler',type=Path,default=ROOT/'target/release/clust')
    args=parser.parse_args()
    if not __debug__ or platform.system()!='Darwin' or platform.machine()!='arm64':
        parser.error('Use Darwin arm64 and enable assertions')
    if args.stage=='prepare':
        prepare(args.compiler.resolve())
    else:
        run(args.stage,args.compiler.resolve())
