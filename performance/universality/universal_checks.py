"""Reproduce the measured U modules and test specializations outside the timed workloads."""
import argparse
import ctypes
from hashlib import sha256
import json
from pathlib import Path
import random
from statistics import median
import subprocess as sp

from semantic import OUT, HERE, ROOT, build, digest, emit, obj
from semantic_controls import compilation, failure_probe, matched_object, measure_schedule, read, variants
from equivalent import program


def recheck(compiler, alternate):
    info = read('equivalent-controls' if alternate else 'universal-controls')
    source = OUT/('equivalent.cl' if alternate else 'kernels.cl')
    if alternate:
        assert source.read_text()==program() and digest(source)==info['equivalent_source']
    else:
        assert digest(source)==info['source']
    baseline = info['alt-baseline-puro']['ir'] if alternate else info['ir']
    previous = info['alt-frozen-s6-app']['ir'] if alternate else info['s6_ir']
    hashes = {}
    for mode in ('default','s6','u0','u1','u2','u3'):
        ir,_ = emit(compiler,None if mode=='default' else mode,source=source)
        if mode.startswith('u'):
            stage = read(('alt-' if alternate else '')+mode)
            assert stage['complete'] and len(stage['samples'])==900
            want = stage['build']['candidate_ir']
            if not alternate or mode=='u0':
                assert want==previous
        else:
            want = baseline if mode=='default' else previous
        hashes[mode] = sha256(ir).hexdigest()
        if hashes[mode]!=want:
            raise ValueError(f'{source.name} {mode} differs from measured IR')
    print(source.name,'all release modules matched',flush=True)
    return hashes


def guards(compiler, source):
    ir,_ = emit(compiler,'u3',source=source)
    for symbol,limit,small in [(b'%sf.n',268435456,256),(b'%sum.n',72340172838076673,16)]:
        check = b'icmp ule i64 '+symbol+b', '
        guard = check+str(limit).encode()
        assert ir.count(guard)==1
        ir = ir.replace(guard,check+str(small).encode())
    info = read('equivalent-controls')
    assert digest(OUT/'cases.bin')==info['model']
    key = obj('universal-guard',ir)
    build.verify(info,build.link_flags(),['universal-guard'],{})
    return dict(ir=key,examples=info['cases_per_build'])


def observers(compiler):
    text = (HERE/'equivalent.cl').read_text()
    helper = text[text.index('fn measure('):text.index('fn deliver(')]
    src = OUT/'observe.cl'
    src.write_text('pub extern "C" '+helper)
    ir,log = emit(compiler,'u3',True,src)
    assert 'SEM U1 ' in log
    obj('observe',ir)
    image = OUT/'observe.dylib'
    build.run('clang','-dynamiclib',OUT/'observe.o','-o',image)
    func = ctypes.CDLL(str(image)).measure
    func.argtypes = [ctypes.c_char_p,ctypes.c_size_t]
    func.restype = ctypes.c_uint64
    rng = random.Random(582)
    count = 0
    for n in [*range(260),511,512,513,131073]:
        for data in [rng.randbytes(n),bytes([255])*n]:
            assert func(data,n)==sum(data)
            count += 1
    print(count,'independent byte sums',flush=True)
    fixture = (HERE/'incremental.cl').read_text()
    wrappers = ('fn sum_rows(a:Array<u8>):u64 { return inspect(a); }\n'
                'fn inspect(a:Array<u8>):u64 { return measure(a); }\n')
    src = OUT/'forwarded.cl'
    src.write_text(fixture[:fixture.index('fn sum_rows(')]+helper+wrappers+fixture[fixture.index('pub extern'):])
    return src,dict(examples=count,ir=sha256(ir).hexdigest())


def incremental(compiler, source):
    fixture = OUT/'updates.bin'
    fixture.write_bytes(random.Random(5481).randbytes(3*1024+2))
    builds = {}
    for mode in ['u2','u3']:
        ir,log = emit(compiler,mode,True,source)
        assert ('SEM S5 ' in log)==(mode=='u3')
        name = 'updates-'+mode
        key = obj(name,ir)
        build.run(*build.RUST,'-Coverflow-checks=yes',HERE/'incremental.rs',
                  '-Clink-arg='+str(OUT/(name+'.o')),'-o',OUT/name)
        build.run(OUT/name,fixture,'0',timeout=30)
        builds[mode] = dict(ir=key,binary=digest(OUT/name),reps=128 if mode=='u2' else 8192,samples=[])
    for r in range(13):
        for mode in (list(builds) if r%2 else reversed(builds)):
            b = builds[mode]
            ns = int(sp.check_output([OUT/('updates-'+mode),fixture,str(b['reps'])],timeout=30))
            if r:
                b['samples'].append(ns)
    for mode,b in builds.items():
        b['median_us'] = round(median(b['samples'])/b['reps']/1000,5)
        print('forwarded observations',mode,b['median_us'],flush=True)
    return dict(builds=builds,driver=digest(HERE/'incremental.rs'),source=digest(source),fixture=digest(fixture))


def same_algorithm(compiler, source):
    info = read('equivalent-controls')
    for key in ('world','world-tail'):
        assert digest(OUT/(key+'.bin'))==info['fixtures'][key]['sha256']
    ir,log = emit(compiler,'u3',True,source)
    assert 'selected=udot256' in log and 'SEM U2 ' in log
    key = obj('release-u3',ir)
    assert key==read('alt-u3')['build']['candidate_ir']
    matched_object(ir)
    modes = ['release-u3','same-arm64']
    build.verify(info,build.link_flags(),modes,{})
    info.update(candidate=digest(compiler),candidate_ir=key,script=digest(Path(__file__)),
                controls=digest(HERE/'semantic_controls.py'),assembly=digest(HERE/'semantic_world.s'))
    measure_schedule(info,modes,'universal-schedule')


def main(compiler, baseline, s6):
    alt = OUT/'equivalent.cl'
    data = dict(compiler=digest(compiler),script=digest(Path(__file__)),
                controls=digest(HERE/'semantic_controls.py'),
                canonical=recheck(compiler,False),alternate=recheck(compiler,True))
    source,data['sum'] = observers(compiler)
    data['guard'] = guards(compiler,alt)
    data['variants'] = variants(compiler,'u3',alt,source)
    data['failures'] = {}
    for kernel,src in (('world',alt),('updates',source)):
        reference = failure_probe(emit(compiler,source=src)[0].decode(),kernel)
        if reference!=failure_probe(emit(compiler,'u3',source=src)[0].decode(),kernel):
            raise ValueError('Changed allocation or failure behavior in '+kernel)
        data['failures'][kernel] = reference
    data['updates'] = incremental(compiler,source)
    (OUT/'universal-checks.json').write_text(json.dumps(data,indent=2)+'\n')
    compilation(baseline,compiler,s6)
    same_algorithm(compiler,alt)


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--compiler',type=Path,default=ROOT/'target/release/clust')
    parser.add_argument('--baseline',type=Path,default=OUT/'baseline')
    parser.add_argument('--s6',type=Path,default=OUT/'frozen-s6')
    args = parser.parse_args()
    if not __debug__:
        parser.error('Enable assertions')
    main(args.compiler.resolve(),args.baseline.resolve(),args.s6.resolve())
