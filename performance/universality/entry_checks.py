"""Check internal entries against independent oracles and time the activated paths."""
import ctypes as ct
from hashlib import sha256
from pathlib import Path
import subprocess as sp

import advance_checks as checks
import fragment_checks as old
from entries import COMPILER, WORK, STAGE, save, read, ARCHIVE
from semantic import OUT, HERE, emit, digest

SELECTORS = ('a8', STAGE)
EXPECTED = {'world':'SEM S1 ', 'logs':'SEM S2 ', 'words':'SEM V3 '}


def source(case, style):
    if case=='words':
        program = (HERE/'fragments.cl').read_text()
        start = 'var i: usize'
        prefix = 'if input.len() == 1 { return 61; } '
        if style=='join':
            prefix = 'var bias: u64 = 7; if input.len() > 5 { bias = 12; } '
            program = program.replace('return 7 + total', 'return bias + total')
        return program.replace(start, prefix+start)
    head = 'if data.len() == 1 { return 61; } '
    end = 'total + (tick as u64) + (j as u64)' if case=='world' else 'count + (start as u64)'
    if style=='join':
        head = 'var bias: u64 = 4; if data.len() > 5 { bias = 9; } '
        end += ' + bias'
    if style=='conditional':
        return old.source(case, 'return '+end+'; } return 5;', 'if data.len() > 2 { ')
    if style=='fault':
        end += ' + 18446744073709551615'
    if style=='prior':
        head = 'var z: usize = 0; while z < data.len() { z += 1; } '
        end += ' + (z as u64)'
    if style=='zero':
        return old.source(case,'return '+end+';').replace('tick < 32','tick < 0')
    if style=='separator':
        return old.source(case,'return '+end+';').replace('start, 10)', 'start, 59)')
    return old.source(case,'return '+end+';',head)


def oracle(case, style, data):
    n = len(data)
    if style=='guard' and n==1:
        return 61
    if style=='conditional' and n<=2:
        return 5
    if case=='words':
        return 7+n*65536 + (5 if style=='join' and n>5 else 0)
    if case=='world':
        if style=='zero':
            return n//2 + sum((i+1)*v for i,v in enumerate(data[:n//2]))
        result = old.score(case,data) + 32 + n//2
    else:
        sep = b';' if style=='separator' else b'\n'
        count = sum(b'ERROR' in line for line in data.split(sep))
        result = count + n + int(n>0 and not data.endswith(sep))
    if style=='join':
        result += 9 if n>5 else 4
    if style=='prior':
        result += n
    return result


def compare(case, style, values):
    key = case+'-'+style
    src = WORK/(key+'.cl')
    src.write_text(source(case,style))
    symbol = 'folded' if case=='words' else case
    info = dict(source=digest(src), checked=0, ir={}, plans={})
    calls = {}
    if style=='guard':
        data = (OUT/(case+'.bin')).read_bytes() if case!='words' else bytes(65538)
        count = {'world':128, 'logs':32,'words':32}[case]
        expected = oracle(case,style,data)*count
        info['input'] = sha256(data).hexdigest()
    for mode in SELECTORS:
        ir, report = emit(COMPILER, mode, True, src)
        assert ir==emit(COMPILER,mode,False,src)[0]
        assert (EXPECTED[case] in report)==(mode==STAGE), (key,mode,report[:1600])
        assert ('SEAL A8.2 ' in report)==(mode==STAGE), (key,mode)
        info['plans'][mode] = [s for s in report.splitlines() if 'A8.2 ' in s]
        info['ir'][mode] = sha256(ir).hexdigest()
        lib = checks.library(ir,key+'-'+mode.replace('.','-'))
        f = getattr(lib,symbol)
        f.argtypes = [ct.c_char_p,ct.c_size_t]
        f.restype = ct.c_uint64
        for sample in values:
            actual = f(sample,len(sample))
            assert actual==oracle(case,style,sample),(key,mode,len(sample),actual)
            info['checked'] += 1
        if style=='guard':
            run = lib.sample_app
            run.argtypes = [ct.c_void_p,ct.c_char_p,ct.c_size_t,ct.c_size_t]
            run.restype = ct.c_uint64
            calls[mode] = lambda run=run,f=f: run(f,data,len(data),count)
    if calls:
        info['timing'] = checks.trial(calls,count,expected)
    print(key,info['checked'],info.get('timing',{}).get('ratio',''),flush=True)
    return info


def faults(case):
    src = WORK/(case+'-fault.cl')
    src.write_text(source(case,'fault'))
    c = src.with_suffix('.c')
    c.write_text('#include <stdlib.h>\n#include <stdint.h>\n'
                 'extern uint64_t '+case+'(const unsigned char *, size_t);\n'
                 '_Noreturn void saw_abort(void){_Exit(91);}\n'
                 'int main(int argc, char **argv){const unsigned char d[]="ERROR";'
                 'return '+case+'(d,argc==1?1:5)==61?0:1;}\n')
    results = {}
    for mode in SELECTORS:
        ir, report = emit(COMPILER,mode,True,src)
        assert ('SEAL A8.2 ' in report)==(mode==STAGE)
        assert b'@abort(' in ir
        path = WORK/(case+'-fault-'+mode.replace('.','-')+'.ll')
        path.write_bytes(ir.replace(b'@abort(',b'@saw_abort('))
        exe = path.with_suffix('')
        sp.run([*checks.CLANG,path,c,'-o',exe],check=True)
        results[mode]=[sp.run([exe,*args],capture_output=True,timeout=10).returncode
                       for args in ([],['nonempty'])]
        assert results[mode]==[0,91], (case,mode,results)
    return results


def main():
    if not __debug__:
        raise RuntimeError('Assertions required')
    WORK.mkdir(exist_ok=True,parents=True)
    checks.WORK = WORK
    inputs = old.corpus()+[b';',b'ERROR;ERROR',b';ERR;ERROR;',b'ERROR;',b';ERROR;\n',b'X']
    data = dict(compiler=digest(COMPILER), script=digest(Path(__file__)), inputs=len(inputs),
                checks=digest(Path(old.__file__)), cases={}, faults={})
    assert data['checks']==read(ARCHIVE/'continuations.json')['script']
    for case in ('world','logs','words'):
        styles = ['guard','join']
        if case!='words':
            styles.extend(['conditional','prior','zero' if case=='world' else 'separator'])
        values = inputs if case!='words' else [bytes(n) for n in checks.SIZES]
        for style in styles:
            data['cases'][case+'-'+style] = compare(case,style,values)
        if case!='words':
            data['faults'][case] = faults(case)
    save(WORK/'cases.json',data)


if __name__=='__main__':
    main()
