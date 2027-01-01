"""Recheck the recorded IR with a release CLI and isolate the ARM64 schedule."""
import argparse
import hashlib
import json
import os
import re
import difflib
from pathlib import Path
from statistics import median
import subprocess as sp
import tempfile
import time

from semantic import OUT, HERE, ROOT, build, cases, digest, emit, measure, obj, paired


def read(name):
    return json.loads((OUT/(name+'.json')).read_text())


def compilation(baseline, compiler, frozen_s6=None, frozen_u3=None):
    # Compare the optimized CLI and the frozen application controls.
    base = read('controls')
    if digest(baseline)!=base['compiler'] or digest(OUT/'kernels.cl')!=base['source']:
        raise ValueError('Stale baseline or module')
    hashes = {'baseline':base['ir'], 'default':base['ir']}
    if frozen_s6:
        frozen = read('universal-controls')
        if digest(frozen_s6)!=frozen['s6_compiler']:
            raise ValueError('Stale S6 control')
        hashes['s6'] = frozen['s6_ir']
    stages = [f'u{i}' for i in range(4)] if frozen_s6 else [f's{i}' for i in range(7)]
    if frozen_u3:
        frozen = read('symbolic-controls')
        if digest(frozen_u3)!=frozen['u3_compiler']:
            raise ValueError('Stale U3 control')
        hashes['u3'] = frozen['u3_ir']
        stages = [f'v{i}' for i in range(4)]
    for name in stages:
        archived = read(name)
        if not archived['complete'] or archived['build']['source']!=base['source']:
            raise ValueError(name)
        hashes[name] = archived['build']['candidate_ir']
    modes = list(hashes)
    observations = {k:[] for k in modes}
    for r in range(2*len(modes)+1):
        for pos,mode in enumerate(modes[r%len(modes):]+modes[:r%len(modes)]):
            binary = baseline if mode=='baseline' else compiler
            if frozen_s6 and mode=='s6':
                binary = frozen_s6
            if frozen_u3 and mode=='u3':
                binary = frozen_u3
            env = {k:v for k,v in os.environ.items() if not k.startswith('CLUST_')}
            env.update(CLUST_RUSTC='/missing',CLUST_CARGO='/missing')
            if mode.startswith(('s','u','v')):
                env['CLUST_SEMANTIC'] = mode
            cmd = [binary,'emit-llvm',OUT/'kernels.cl','--release','--overflow-checks=on']
            with tempfile.TemporaryFile(dir=OUT) as out:
                start = time.monotonic_ns()
                with sp.Popen(cmd,stdout=out,env=env,cwd=ROOT) as p:
                    _,status,usage = os.wait4(p.pid,0)
                    ns = time.monotonic_ns()-start
                    p.returncode = os.waitstatus_to_exitcode(status)
                    if p.returncode:
                        raise sp.CalledProcessError(p.returncode,cmd)
                out.seek(0)
                if hashlib.sha256(out.read()).hexdigest()!=hashes[mode]:
                    raise RuntimeError(f'{mode} differs from the measured module')
            if r:
                observations[mode].append(dict(round=r, position=pos, ns=ns, rss_bytes=usage.ru_maxrss))
    summary = {}
    for mode,rows in observations.items():
        summary[mode] = dict(ms=round(median(x['ns'] for x in rows)/1e6,3),
                             mib=round(median(x['rss_bytes'] for x in rows)/2**20,3),
                             relative_to_default=paired(observations['default'], rows))
        print(mode,summary[mode],flush=True)
    data = dict(baseline=digest(baseline), compiler=digest(compiler), source=base['source'],
                script=digest(Path(__file__)), hashes=hashes, summary=summary, observations=observations)
    if frozen_s6:
        data['s6_compiler'] = digest(frozen_s6)
    name = 'universal-compile.json' if frozen_s6 else 'semantic-compile.json'
    if frozen_u3:
        data['u3_compiler'] = digest(frozen_u3)
        name = 'symbolic-compile.json'
    (OUT/name).write_text(json.dumps(data,indent=2)+'\n')


def failure_probe(ir, kernel):
    for old,new in (('realloc','lab_alloc'),('free','lab_free'),('abort','lab_abort')):
        assert '@'+old+'(' in ir
        ir = ir.replace('@'+old+'(', '@'+new+'(')
    src = OUT/'trace.ll'
    src.write_text(ir)
    exe = OUT/'trace'
    build.run(*build.CLANG[:-1],'-DKERNEL='+kernel,src,HERE/'semantic_probe.c','-o',exe)
    traces = []
    for i in range(4):
        p = sp.run([exe,str(i)],capture_output=True,timeout=10)
        assert p.returncode in (0,97) and (i!=0 or p.returncode==0) and (i!=2 or p.returncode==97)
        traces.append(dict(status=p.returncode, stdout=p.stdout.decode(), stderr_sha256=hashlib.sha256(p.stderr).hexdigest()))
    return traces


def variants(compiler, stage='s6', source=None, observers=None):
    """Compile fresh inputs with different names, constants, and table lifetimes."""
    import ctypes
    import random

    kernels = (source or OUT/'kernels.cl').read_text()
    recurrence = kernels[kernels.index('pub extern "C" fn world('):kernels.index('fn word(')]
    records = kernels[kernels.index('fn locate('):kernels.index('// Packed component')]
    records = records.replace('ERROR', 'EEL').replace('start, 10)', 'start, 124)').replace('logs(', 'search(')
    program = 'use core.bytes.{append_range,append_zeros,match_text};\n'+records
    if source:
        program += kernels[kernels.index('fn classify('):kernels.index('pub extern "C" fn mq(')]
    ticks = [0,1,7,128,255]
    for tick in ticks:
        program += recurrence.replace('world(',f'step{tick}(').replace('tick < 32',f'tick < {tick}')
    updates = (observers or HERE/'incremental.cl').read_text().split('\n',1)[1]
    updates = updates.replace('    var rows:', '    var pass: usize = 0;\n    var result: u64 = 0;\n    while pass < 3 {\n    var rows:')
    updates = updates.replace('    var result: u64 = 0;\n    var i:', '    var i:')
    updates = '    pass += 1;\n    }\n    return result;'.join(updates.rsplit('    return result;',1))
    src = OUT/'variants.cl'
    src.write_text(program+updates)
    ir,log = emit(compiler,stage,True,src)
    if stage=='u3':
        assert log.count('SEM U2 ')==len(ticks) and 'SEM U3 ' in log and 'SEM U0 m0::measure provisional=24 confirmed=24' in log
    plans = [s for s in log.splitlines() if s.startswith(('SEM S1 ','SEM S2 ','SEM S5 '))]
    assert len(plans)==len(ticks)+2, plans
    obj('variants',ir)
    image = OUT/'variants.dylib'
    build.run('clang','-dynamiclib',OUT/'variants.o','-o',image)
    lib = ctypes.CDLL(str(image))
    count = 0

    def check(name,data,want):
        nonlocal count
        function = getattr(lib,name)
        function.argtypes = [ctypes.c_char_p,ctypes.c_size_t]
        function.restype = ctypes.c_uint64
        got = function(data,len(data))
        if got!=want:
            raise ValueError((name,len(data),got,want))
        count += 1

    rng = random.Random(681)
    for n in [*range(65),127,128,129,255,256,257,511,512,513,4097,65536]:
        data = (bytes(range(256))*256+bytes(i for i in range(256) for _ in range(256))
                if n==65536 else rng.randbytes(2*n+n%2))
        pos = bytearray(data[:n])
        vel = data[n:n+n]
        start = 0
        for tick in ticks:
            for _ in range(start,tick):
                for i,v in enumerate(vel):
                    pos[i] = (pos[i]+v) & 255
            check(f'step{tick}',data,sum((i+1)*v for i,v in enumerate(pos)))
            start = tick
    for n in range(160):
        data = bytes(rng.choice(b'EEL|EE\x00') for _ in range(n))+b'|EEEL|EE|L|EEL'
        check('search',data,sum(b'EEL' in s for s in data.split(b'|')))
        table = bytearray(4096)
        value = 0
        raw = rng.randbytes(n)
        for i in range(0,n-2,3):
            table[raw[i]+256*(raw[i+1]&15)] = raw[i+2]
            value += sum(table)
        check('updates',raw,3*value)
    print(count,'variant observations',flush=True)
    return dict(observations=count, source=digest(src), plans=plans, ir=digest(OUT/'variants.ll'))


def instructions(reference='baseline-puro.s', candidate='release-s6.s', label='s6'):
    """Compare the exported bodies after stripping comments and local label IDs."""
    def body(file, name):
        asm = (OUT/file).read_text()
        start = asm.index('\n_'+name+':')
        text = asm[start:asm.index('; -- End function',start)]
        labels = {}
        text = re.sub(r'L(?:loh|BB)\d+',lambda m:labels.setdefault(m[0],f'L{len(labels)}'),text)
        return [s for row in text.splitlines() if (s:=row.split(';')[0].strip())]
    result = {}
    for key in ('graph','kv','world','logs','mq'):
        a = body(reference,key)
        b = body(candidate,key)
        record = {'baseline_lines':len(a),label+'_lines':len(b),'same':a==b}
        if key in ('graph','kv'):
            record['difference'] = list(difflib.unified_diff(a,b,n=1,lineterm=''))
        if key=='world':
            record['dot_products'] = sum(line.startswith('udot') for line in b)
        result[key] = record
    return result


def matched_object(ir):
    # Preserve the Clust guard, allocation, copy, cleanup and cold paths.
    text = ir.decode()
    assert text.count('sf.enter:')==text.count('sf.exit:')==1
    assert text.count('%sf.d = mul i8 %sf.qv, 32')==1
    first = text.index('  %sf.factor =')
    end = text.index('sf.exit:',first)
    host = text[:first]+'  %sf.result = call i64 @clust_advance(ptr %sf.x, ptr %sf.v, i64 %sf.n)\n  br label %sf.exit\n'+text[end:]
    obj('schedule-host',(host+'\ndeclare i64 @clust_advance(ptr, ptr, i64)\n').encode())
    build.run('clang','-c','-arch','arm64',HERE/'semantic_world.s','-o',OUT/'schedule.o')
    build.run('ld','-r','-arch','arm64',OUT/'schedule-host.o',OUT/'schedule.o','-o',OUT/'same-arm64.o')


def measure_schedule(info, modes, name):
    tests = {k:dict(cases()[k],modes=modes,rounds=20) for k in ('world','world-tail')}
    measure.rotate(info,None,tests,OUT/(name+'.json'),False)
    data = read(name)
    if not data['complete'] or len(data['samples'])!=80:
        raise ValueError('Incomplete matched comparison')
    for test,case in tests.items():
        groups = [[x for x in data['samples'] if x['test']==test and x['mode']==m] for m in modes]
        print(test,*[round(median(x['ns'] for x in g)/case['reps']/1000,5) for g in groups],
              paired(groups[1],groups[0]),flush=True)


def compare(compiler):
    links = build.link_flags()
    info = read('controls')
    if digest(OUT/'cases.bin')!=info['model'] or digest(OUT/'baseline-puro.ll')!=info['ir']:
        raise RuntimeError('Stale reference program or test corpus')
    for key in ('world','world-tail'):
        if digest(OUT/(key+'.bin'))!=info['fixtures'][key]['sha256']:
            raise RuntimeError('Stale World fixture')
    ir,log = emit(compiler,'s6',True)
    if 'selected=udot256' not in log or obj('release-s6',ir)!=read('s6')['build']['candidate_ir']:
        raise ValueError('Expected the measured S6 dot-product module')
    matched_object(ir)
    # Diagnostic build exercises the original checked loop for lengths > 256.
    guard = b'icmp ule i64 %sf.n, 268435456'
    assert ir.count(guard)==1
    obj('guard',ir.replace(guard,b'icmp ule i64 %sf.n, 256'))
    modes = ['release-s6','same-arm64']
    build.verify(info,links,[*modes,'guard'],{})
    probes = {}
    for kernel in ('kv','world','updates'):
        src = HERE/'incremental.cl' if kernel=='updates' else OUT/'kernels.cl'
        before = emit(compiler,source=src)[0].decode()
        after = emit(compiler,'s6',source=src)[0].decode()
        probes[kernel] = failure_probe(before,kernel)
        if failure_probe(after,kernel)!=probes[kernel]:
            raise RuntimeError('Allocation or fault trace changed in '+kernel)
    info.update(probes=probes,variants=variants(compiler),instructions=instructions(),
                compiler=digest(compiler),script=digest(Path(__file__)),
                assembly=digest(HERE/'semantic_world.s'),harness=digest(HERE/'semantic_probe.c'))
    measure_schedule(info,modes,'same-schedule')


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--compiler',type=Path,default=ROOT/'target/release/clust')
    parser.add_argument('--baseline',type=Path,default=OUT/'baseline')
    args = parser.parse_args()
    if not __debug__:
        parser.error('Enable assertions')
    compilation(args.baseline.resolve(),args.compiler.resolve())
    compare(args.compiler.resolve())
