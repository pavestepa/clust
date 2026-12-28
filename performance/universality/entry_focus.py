"""Measure the live-output variants with independent native implementations."""
from hashlib import sha256
from pathlib import Path
import struct
import subprocess as sp
import tempfile

import entries as e
import entry_checks as checks
from semantic import OUT, HERE, ROOT, NAMES, digest, measure, build, emit
from semantic_bench import order
from fragment_layout import symbol

FOCUS = ('world', 'logs')


def replace(text, old, new):
    assert text.count(old)==1, old
    return text.replace(old, new)


def kernel(case, lang):
    original, edited = e.builds.kernel(case, lang)
    if case not in FOCUS:
        return edited
    if lang=='cl':
        return checks.source(case,'guard')
    if lang=='rs':
        extra = ('32 + (data.len()/2) as u64' if case=='world' else
                 'data.len() as u64 + u64::from(!data.is_empty() && data.last()!=Some(&10))')
        key = 'kernel!('+case+', data, {'
        code = replace(original, key, key+'\n    if data.len()==1 { return 61; }')
        return replace(code, '\n});', '\n        + '+extra+'\n});')
    if lang=='cpp':
        code = replace(original, 'size len) {', 'size len) {\n    if (len==1) return 61;')
        if case=='world':
            return replace(code, 'return result;', 'return result + 32 + n;')
        return replace(code, 'return count;', 'return count + len + (len && end[-1]!=10);')
    assert lang=='s'
    # x1 holds the input length at entry. The existing world implementation
    # retains the halved length in x20 across the allocator calls.
    label = '_'+case+':'
    code = replace(original,label,label+'''
    cmp x1, #1
    b.ne Lguard_ok
    mov x0, #61
    ret
Lguard_ok:''')
    if case=='world':
        code = replace(code, '    mov x0, x22', '    add x0, x22, x20\n    add x0, x0, #32')
        return replace(code, 'Lempty:\n    mov x0, #0','Lempty:\n    mov x0, #32')
    # Preserve the terminal cursor in x7. Reading the last byte requires
    # a nonempty range, even when the scan has no possible token start.
    code = replace(code, '    add x1, x0, x1', '''    mov x7, x1
    add x1, x0, x1
    cbz x7, Lready
    ldurb w8, [x1, #-1]
    cmp w8, #10
    cinc x7, x7, ne
Lready:''')
    return replace(code, '    mov x0, x2', '    add x0, x2, x7')


def answers(case,data,old):
    if case not in FOCUS:
        return old
    return checks.oracle(case,'guard',data)


def inputs(old):
    raw = (e.f.WORK/'edited.bin').read_bytes()
    assert sha256(raw).hexdigest()==old['answers']
    result = e.WORK/'guard.bin'
    count = pos = 0
    with result.open('wb') as out:
        while pos<len(raw):
            kind,size,expected = struct.unpack_from('<BIQ',raw,pos)
            pos += 13
            data = raw[pos:pos+size]
            pos += size
            assert len(data)==size
            value = answers(NAMES[kind],data,expected)
            out.write(struct.pack('<BIQ',kind,size,value))
            out.write(data)
            count += 1
    assert count==1040
    return result


def run():
    old = e.read(e.WORK/'edits.json')['build']
    assert old['compiler']==digest(e.COMPILER)
    oracle = inputs(old)
    info = dict(compiler=old['compiler'], script=digest(Path(__file__)),
                cases_per_build=1040,answers=digest(oracle),sources={},binaries={},
                graph={},plans={},fixtures={},compilation=[])
    for case in NAMES:
        fixture = old['fixtures'][case]
        data = (OUT/(case+'.bin')).read_bytes()
        assert sha256(data).hexdigest()==fixture['sha256']
        info['fixtures'][case] = dict(fixture,expected=answers(case,data,fixture['expected']))
    lib = 'target/release/libclust_runtime.rlib'
    deps = sorted({str(p.parent) for p in (ROOT/'target/release/build').glob('*/*/out/*.rlib')
                   if p.name.startswith(('libbitflags-', 'liberrno-', 'liblibc-', 'librustix-'))})
    links = ['--extern','clust_runtime='+lib,'-Ldependency='+str(ROOT/'target/release'),
             *['-Ldependency='+p for p in deps]]
    versions = {m:{'rust':'rs','cpp':'cpp','arm64':'s'}.get(m,'cl') for m in e.MODES}
    # Link graph first in every run to avoid changing its address with the
    # size of the two optimized functions. Only the two changed cases need
    # extra native build measurements.
    for mode,lang in versions.items():
        args = []
        with tempfile.TemporaryDirectory(dir=e.WORK) as tmp:
            for case in ('graph','kv','mq','logs','world'):
                src = Path(tmp)/(case+'.'+lang)
                src.write_text(kernel(case,lang))
                key = digest(src)
                assert key==info['sources'].setdefault(case,{}).setdefault(lang,key)
                obj = src.with_suffix('.o')
                e.builds.compile_one(mode,lang,False,src,obj,[])
                if mode in ('a8',e.STAGE) and case in FOCUS:
                    ir,report = emit(e.COMPILER,mode,True,src)
                    assert ir==src.with_suffix('.ll').read_bytes()
                    assert ('ARCO A8.2 ' in report)==(mode==e.STAGE)
                    info['plans'].setdefault(mode,{})[case]=[s for s in report.splitlines() if 'A8.2 ' in s]
                args.append('-Clink-arg='+str(obj))
            dest = OUT/('guard-'+mode)
            build.run(*build.RUST, '-Coverflow-checks=yes', *links, HERE/'driver.rs',
                      *args, '-Clink-arg=-lc++','-o',dest)
            info['binaries'][dest.name] = digest(dest)
            info['graph'][mode] = symbol(dest)
            assert int(sp.check_output([dest,'verify',oracle],timeout=60))==1040
            print(mode, 'verified all 1040 results',flush=True)
    for case in FOCUS:
        for i in range(len(e.MODES)+1):
            for pos,mode in enumerate(order(max(0,i-1),len(e.MODES),e.MODES)):
                lang = versions[mode]
                with tempfile.TemporaryDirectory(dir=e.WORK) as tmp:
                    src = Path(tmp)/(case+'.'+lang)
                    src.write_text(kernel(case,lang))
                    assert digest(src)==info['sources'][case][lang]
                    stat = e.builds.compile_one(mode,lang,False,src,src.with_suffix('.o'),[])
                    if i:
                        info['compilation'].append(dict(mode=mode,case=case,round=i,position=pos,**stat))
    dest = e.WORK/'guard.json'
    measure.rotate(info,None,e.plan_for('guard-'),dest,False)
    e.summarize_edits(dest,'guard-')


if __name__=='__main__':
    if not __debug__:
        raise RuntimeError('Assertions required')
    e.setup()
    run()
