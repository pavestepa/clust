"""Differential checks of the code that runs after an A8 fragment."""
import ctypes as ct
from pathlib import Path
import random
import subprocess as sp

import advance_checks as checks
import review_builds as builds
from semantic import digest, emit
from fragments import WORK, COMPILER, save


def source(case, end, setup=''):
    app = builds.kernel(case,'cl')[0]
    start = 'let n = data.len() / 2;' if case=='world' else 'var start: usize = 0;'
    ret = 'return total;' if case=='world' else 'return count;'
    assert app.count(start)==1 and app.count(ret)==1
    return app.replace(start,setup+start).replace(ret,end)


def score(case, data):
    if case=='logs':
        return sum(b'ERROR' in row for row in data.split(b'\n'))
    n=len(data)//2
    return sum((i+1)*((data[i]+32*data[i+n])%256) for i in range(n))


def corpus():
    r=random.Random(55370)
    values=[b'',b'\n',b'ERROR',b'ERRORERROR',b'ERRO\nR',b'ERROR\nERROR',b'ERROR\n\n',
            b'ERERROR',b'\0ERROR\0',b'\xff'*514]
    for n in [1,2,3,7,15,16,17,31,32,33,255,256,257,511,512,513,1023,2049,4097]:
        values.append(r.randbytes(n))
        values.append((b'XERROR\x00\n\nERROR'+r.randbytes(13))*max(1,n//27))
    for _ in range(80):
        values.append(b'\n'.join(r.choice([b'ERROR',b'',r.randbytes(r.randrange(21)),b'RERRORR'])
                                  for i in range(r.randrange(12))))
    return values


def run():
    checks.WORK = WORK
    inputs=corpus()
    info=dict(compiler=digest(COMPILER), script=digest(Path(__file__)), inputs=len(inputs), cases={})
    for case in ('world','logs'):
        x='total' if case=='world' else 'count'
        tag='SEM S1 ' if case=='world' else 'SEM S2 '
        suffixes=[
            ('plus','',f'return {x} + 1;',lambda v:v+1),
            ('left','',f'return 7 + {x} * 3;',lambda v:7+v*3),
            ('branch','let bias: u64 = 9; ',f'if {x} > 10 {{ return {x} - bias; }} return bias + {x};',
                lambda v:v-9 if v>10 else v+9),
        ]
        for label,setup,expr,expected in suffixes:
            name=case+'-'+label
            src=WORK/(name+'.cl')
            src.write_text(source(case,expr,setup))
            result=dict(source=digest(src),ir={},checked=0)
            for mode in ('a7','a8'):
                ir, report=emit(COMPILER,mode,True,src)
                assert (tag in report)==(mode=='a8'),(name,mode,report[-1300:])
                assert ('SEAL A8 ' in report)==(mode=='a8')
                assert ir==emit(COMPILER,mode,False,src)[0]
                lib=checks.library(ir,name+'-'+mode)
                fn=getattr(lib,case)
                fn.argtypes=[ct.c_char_p,ct.c_size_t]
                fn.restype=ct.c_uint64
                for data in inputs:
                    actual=fn(data,len(data))
                    assert actual==expected(score(case,data)),(name,mode,len(data),actual)
                    result['checked']+=1
                result['ir'][mode]=digest(WORK/(name+'-'+mode+'.ll'))
            info['cases'][name]=result
        # The fast loop must rejoin the original checked addition. An empty
        # input succeeds and a nonzero result still faults after the loop.
        src=WORK/(case+'-fault.cl')
        src.write_text(source(case,'return '+x+' + 18446744073709551615;'))
        driver=WORK/(case+'-fault.c')
        driver.write_text('#include <stdint.h>\n#include <stdlib.h>\n'
                          'extern uint64_t '+case+'(const unsigned char *, size_t);\n'
                          '_Noreturn void saw_abort(void) { _Exit(91); }\n'
                          'int main(int argc, char **argv){const unsigned char data[]="ERROR";'
                          'return '+case+'(data,argc==1?0:5)==UINT64_MAX?0:1;}\n')
        rows={}
        for mode in ('a7','a8'):
            ir, report=emit(COMPILER,mode,True,src)
            assert (tag in report)==(mode=='a8')
            obj=WORK/(case+'-fault-'+mode+'.ll')
            assert b'@abort(' in ir
            obj.write_bytes(ir.replace(b'@abort(',b'@saw_abort('))
            exe=obj.with_suffix('')
            sp.run([*checks.CLANG,obj,driver,'-o',exe],check=True)
            out=[sp.run([exe,*args],capture_output=True,timeout=10) for args in ([],['nonempty'])]
            assert [v.returncode for v in out]==[0,91],(case,mode,out)
            rows[mode]=[v.returncode for v in out]
        info['cases'][case+'-fault']=rows
        print(case,'validated',len(inputs)*6,'values and checked overflow',flush=True)
    save(WORK/'continuations.json',info)


if __name__=='__main__':
    if not __debug__:
        raise RuntimeError('Assertions required')
    WORK.mkdir(exist_ok=True,parents=True)
    run()
