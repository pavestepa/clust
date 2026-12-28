"""Recheck A8.3 programs and measure the growth policy on 2 to 6 reductions."""
import ctypes as ct
from hashlib import sha256
from pathlib import Path
import subprocess as sp
import tempfile

import reuse as bench
from reuse import checks, builds, COMPILER, WORK, PRIOR, STAGE, save, digest, emit

MODES = (PRIOR, STAGE)


def portable(src):
    env = dict(builds.BASE, CLUST_SEMANTIC=STAGE, CLUST_SEMANTIC_PORTABLE='1', CLUST_PURO_EXPLAIN='1')
    result = sp.run([COMPILER, 'emit-llvm', src, '--release','--overflow-checks=on'],
                    env=env, check=True, capture_output=True)
    assert result.stderr.count(b'ARCO weighted schedule=portable16')==2
    assert b'composed fragments=2' in result.stderr and b'@llvm.aarch64.neon.udot.' not in result.stdout
    lib = checks.checks.library(result.stdout, 'portable-world')
    fn = lib.combined
    fn.argtypes = [ct.c_char_p, ct.c_size_t]
    fn.restype = ct.c_uint64
    samples = checks.inputs('world-world')
    for sample in samples:
        assert fn(sample, len(sample)) == checks.oracle('world-world', sample)
    return dict(checked=len(samples), ir=sha256(result.stdout).hexdigest())


def program(n):
    body = checks.WORD
    for k in range(2,n):
        body = body.replace('return left +', f'''var n{k}:usize=0;
    var sum{k}:u64=0;
    while n{k}<input.len() {{
        sum{k}+=input.at(n{k}) as u64;
        n{k}+=1;
    }}
    return left + sum{k} +''')
    return body


def answer(n, data):
    total = sum(data)
    return 61 if total==17 else (n+1)*total+2*len(data)


def growth():
    report = dict(compiler=digest(COMPILER), script=digest(Path(__file__)), cases={})
    checks.checks.WORK = WORK
    for n in range(2,7):
        src = WORK/('growth-'+str(n)+'.cl')
        src.write_text(program(n))
        row = dict(source=digest(src), modes={}, timing={})
        functions = {}
        for mode in MODES:
            ir,log = emit(COMPILER, mode, True, src)
            assert emit(COMPILER,mode,False,src)[0]==ir
            values = dict(ir=sha256(ir).hexdigest(), ir_bytes=len(ir), selected=log.count('SEM V3 m0::both'),
                          plans=[s for s in log.splitlines() if s.startswith(('ARCO A8.4 ', 'ARCO A8.3 '))], builds=[])
            assert values['selected']==n, (n,mode,values)
            outlined = mode==STAGE and n>3
            assert ir.count(b'define internal fastcc i64 @clust.a84.sum.')==int(outlined)
            assert ir.count(b'call fastcc i64 @clust.a84.sum.')==(n if outlined else 0)
            if mode==STAGE:
                assert 'deferred=0' in log
            lib = checks.checks.library(ir, 'growth-'+str(n)+'-'+mode.replace('.','_'))
            fn = lib.folded
            fn.argtypes = [ct.c_char_p, ct.c_size_t]
            fn.restype = ct.c_uint64
            lib.sample_app.argtypes = [ct.c_void_p,ct.c_char_p,ct.c_size_t,ct.c_size_t]
            lib.sample_app.restype = ct.c_uint64
            functions[mode] = (lib.sample_app,fn)
            samples = checks.inputs('words')
            for data in samples:
                assert fn(data,len(data))==answer(n,data)
            values['checked'] = len(samples)
            row['modes'][mode] = values
        for size,reps in ((33,8192),(65538,32)):
            data = bytes([255])*size
            calls = {m:(lambda run=run, fn=fn:run(fn,data,size,reps)) for m,(run,fn) in functions.items()}
            row['timing'][size] = checks.checks.trial(calls,reps,reps*answer(n,data))
        for r in range(13):
            for mode in MODES[::(-1 if r%2 else 1)]:
                with tempfile.TemporaryDirectory(dir=WORK) as tmp:
                    obj = Path(tmp)/'growth.o'
                    stat = builds.compile_one(mode,'cl',False,src,obj,[])
                    assert digest(src.with_suffix('.ll'))==row['modes'][mode]['ir']
                    if r:
                        row['modes'][mode]['builds'].append(stat)
        print(n, [row['modes'][m]['builds'][0]['size'] for m in MODES],
              [v['ratio'][0] for v in row['timing'].values()], flush=True)
        report['cases'][n] = row
    save(WORK/'growth.json',report)


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Assertions required')
    bench.setup()
    WORK.mkdir(exist_ok=True,parents=True)
    checks.portable_fold = portable
    checks.run()
    growth()
