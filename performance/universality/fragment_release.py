"""Check the A8 release against the A7 inventory and reproduce the compiler."""
import argparse
import ctypes as ct
from hashlib import sha256
from pathlib import Path
from statistics import median
import subprocess as sp

from fragments import ARCHIVE, COMPILER, WORK, read, save
from semantic import OUT, ROOT, HERE, digest, emit
from semantic_bench import order, handler
from architecture_checks import compile_once
import review_checks as previous


def typed():
    # Keep both the reduction and its terminal induction variable live.
    # A full word at every position reaches the u32 bound at 65,537.
    src = HERE/'fragments.cl'
    previous.checks.WORK = WORK
    result = dict(source=digest(src), modes={})
    for mode in ('a7', 'a8'):
        ir, report = emit(COMPILER, mode, True, src)
        assert ir == emit(COMPILER, mode, False, src)[0]
        assert ('SEAL A8 ' in report) == (mode=='a8')
        assert ('SEM V3 ' in report) == (mode=='a8')
        lib = previous.checks.library(ir, 'words-index-'+mode)
        fn = lib.folded
        fn.argtypes = [ct.c_char_p, ct.c_size_t]
        fn.restype = ct.c_uint64
        answers = {}
        for n in previous.checks.SIZES:
            answer = fn(bytes(n), n)
            assert answer == 7 + n * 65536, (mode, n, answer)
            answers[n] = answer
        result['modes'][mode] = dict(ir=sha256(ir).hexdigest(), answers=answers)
    print('Typed sum and index verified at', len(answers), 'lengths', flush=True)
    return result


def process_order():
    """Repeat short CRUD with all six orders of the three equivalent executables."""
    from itertools import permutations
    from service_replay import HERE as prior, bench, replay
    from fragments import SERVICE
    from semantic import paired

    ref = read(SERVICE/'replay.json')
    paths = {'a8':SERVICE/'replay-a8', 'a7':SERVICE/'replay-a7', 'f3':prior/'f3'}
    request, log = WORK/'short.http', WORK/'response.http'
    corpus, expected = bench.corpus(2048)
    request.write_bytes(corpus)
    assert digest(request)==ref['crud']['input_sha256']
    info = dict(corpus=digest(request), requests=len(expected), text={}, binaries={}, samples=[])
    for mode, path in paths.items():
        assert digest(path)==ref['binaries'][mode]
        info['binaries'][mode] = digest(path)
        # Discard the file name and section heading. Compare every instruction.
        lines = sp.check_output(['otool','-t',path]).splitlines()[2:]
        assert len(lines)>100
        info['text'][mode] = sha256(b'\n'.join(lines)).hexdigest()
    assert len(set(info['text'].values()))==1
    for r, sequence in enumerate([tuple(paths)]+list(permutations(paths))*20):
        for pos, mode in enumerate(sequence):
            with request.open('rb') as src, log.open('wb') as out:
                ms, rss = previous.timed([paths[mode]], replay.BATCH, src, out)
            assert digest(log)==ref['crud']['output_sha256'][mode]
            if r:
                info['samples'].append(dict(mode=mode, round=r, position=pos,
                                            ns=round(ms*1e6), peak_rss_bytes=rss))
    rows = {m:[s for s in info['samples'] if s['mode']==m] for m in paths}
    info['ratios'] = {m:paired(group,rows['a8']) for m,group in rows.items()}
    print('Short application repeat', info['ratios'], flush=True)
    return info


def parity():
    old = read(ARCHIVE/'validation.json')
    result = dict(compiler=digest(COMPILER), script=digest(Path(__file__)), programs={}, independent={},
                  typed=typed(), order=process_order())
    for name, program in old['inventory']['programs'].items():
        assert digest(ROOT/name)==program['source']
        rows = {}
        for mode in ('default','a7','a8'):
            env = dict(previous.ENV)
            if mode!='default':
                env['CLUST_SEMANTIC'] = mode
            p = sp.run([COMPILER,'emit-llvm',name,*previous.FLAGS],cwd=ROOT,
                       env=env,capture_output=True,timeout=90)
            assert p.returncode in (0,1) and b'emission fallback' not in p.stderr
            assert b'PURO rejected physical' not in p.stderr
            row = dict(status=p.returncode,diagnostics=sha256(p.stderr).hexdigest(),
                       ir=sha256(p.stdout).hexdigest())
            ref = program['modes']['a7' if mode=='a8' else mode]
            assert row['status']==ref['status'] and row['diagnostics']==ref['diagnostics'],(name,mode)
            if mode!='a8':
                assert row['ir']==ref['ir'],(name,mode)
            rows[mode]=row
        result['programs'][name]=rows
    result['changed']=[p for p,r in result['programs'].items() if r['a7']!=r['a8']]
    print('Inventory',len(result['programs']),result['changed'],flush=True)
    for case,(_,sizes,edited) in previous.oracles.CASES.items():
        src = HERE.parent/'parity'/(case+'.cl')
        assert digest(src)==old['independent'][case]['source']
        answers = [previous.oracles.oracle(case,i) for i in range(4)]
        assert [sha256(v).hexdigest() for v in answers]==old['independent'][case]['answers']
        results = []
        for edit in (False,True):
            source=WORK/(case+'.cl')
            text=src.read_text()
            source.write_text(text.replace(str(sizes[2]),str(edited)) if edit else text)
            ir, _ = emit(COMPILER,'a8',True,source)
            obj=source.with_suffix('.ll')
            obj.write_bytes(ir)
            exe=obj.with_suffix('')
            sp.run([*previous.checks.CLANG,obj,'-o',exe],check=True)
            for i in ([3] if edit else [0,1,2]):
                p=sp.run([exe],input=bytes([min(i,2)]),capture_output=True,check=True,timeout=60)
                assert p.stdout==answers[i] and not p.stderr
                results.append(sha256(p.stdout).hexdigest())
        result['independent'][case]=results
        print(case,'passed',flush=True)
    save(WORK/'parity.json',result)


def modules(compiler):
    sources = [OUT/'kernels.cl', OUT/'equivalent.cl', WORK/'world-plus.cl', WORK/'logs-branch.cl',
               HERE/'observations.cl', HERE/'effects.cl', HERE/'relations.cl']
    hashes={}
    for path in sources:
        ir,_=emit(compiler,'a8',True,path)
        hashes[path.name]=sha256(ir).hexdigest()
    for prefix,name in [('','a8'),('alt-','a8')]:
        assert hashes['equivalent.cl' if prefix else 'kernels.cl']==read(WORK/(prefix+name+'.json'))['build']['candidate_ir']
    records, = (ROOT/'target/service/advance/servers/pairs/release/build').rglob('out/nativePuro.cl')
    http, = (previous.PRIOR/'pairs/release/build').rglob('out/nativePuro.cl')
    for name,src in [('http',http),('application',previous.TODO),('records',records)]:
        hashes[name],_=handler(compiler,src,'a8')
    return hashes


def bootstrap():
    previous.WORK=WORK
    src=WORK/'src'
    sp.run(['python3','-B',ROOT/'compiler/bundle.py','--check','--stage',src],check=True)
    files=sorted(src.glob('*.cl'))
    inventory=''.join(p.name+' '+digest(p)+'\n' for p in files)
    data=dict(compiler=digest(COMPILER),script=digest(Path(__file__)),files=len(files),
              source=sha256(inventory.encode()).hexdigest(),support=digest(ROOT/'compiler/io.c'),
              audit=previous.audit(),samples=[],summary={})
    path=WORK/'self.ll'
    modes=['default','a7','a8']
    for i in range(3):
        for pos,mode in enumerate(order(i,len(modes),modes)):
            sample=compile_once(COMPILER,mode,src/'driver.cl',path if i==0 and mode=='a8' else None)
            data['samples'].append(dict(mode=mode,round=i+1,position=pos,**sample))
            save(WORK/'bootstrap.json',data)
            print(mode,i+1,round(sample['ns']/1e9,4),round(sample['rss_bytes']/2**20,2),flush=True)
    for mode in modes:
        rows=[s for s in data['samples'] if s['mode']==mode]
        assert len({s['ir'] for s in rows})==1
        data['summary'][mode]=dict(seconds=round(median(r['ns'] for r in rows)/1e9,4),
            peak_mib=round(median(r['rss_bytes'] for r in rows)/2**20,3),ir=rows[0]['ir'])
    save(WORK/'bootstrap.json',data)
    exe=WORK/'self'
    sp.run(['clang','-Wno-override-module','-O1','-c',path,'-o',WORK/'self.o'],check=True)
    sp.run(['clang','-O2',ROOT/'compiler/io.c',WORK/'self.o','-o',exe],check=True)
    data['rebuilt']=digest(exe)
    data['modules']=modules(exe)
    assert data['modules']==modules(COMPILER)
    again=compile_once(exe,'a8',src/'driver.cl')
    assert again['ir']==digest(path)==data['summary']['a8']['ir']
    data['fixed_point']=dict(ir=again['ir'],ir_bytes=again['ir_bytes'])
    save(WORK/'bootstrap.json',data)
    print('Reproduced A8 compiler and',len(data['modules']),'modules',flush=True)


if __name__=='__main__':
    if not __debug__:
        raise RuntimeError('Assertions required')
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action',choices=['parity','bootstrap'])
    WORK.mkdir(exist_ok=True,parents=True)
    {'parity':parity,'bootstrap':bootstrap}[parser.parse_args().action]()
