"""Independent result model for typed, projected and control-dependent reads."""
import argparse
import ctypes
import json
from pathlib import Path
import random

from semantic import OUT, HERE, ROOT, build, digest, emit, obj
from symbolic import STAGES


def model(data):
    values = [x*257 for x in data]
    pairs = sum(a+(b if a>2000 else 1) for a,b in zip(values[::2],values[1::2]))
    total = sum(values) + 3*sum(data)*16843009 + len(data)*(len(data)+1)//2
    return total + 5*sum(x>128 for x in data) + 7*pairs + 33*sum(values[2::3])


def check(compiler,stage,guard=False):
    src = HERE/'observations.cl'
    ir,log = emit(compiler,stage,True,src)
    plans = [s for s in log.splitlines() if s.startswith('SEM V')]
    level = -1 if stage=='u3' else STAGES.index(stage)
    required = ['V0 m0::words','V0 m0::amounts','V0 m0::positives']
    if level>=1:
        required.append('V1 m0::keys matched field path depth=2')
    if level>=2:
        required.extend(['V2 m0::pairs','V2 m0::windows'])
    if level>=3:
        required.extend(['V3 m0::words','V3 m0::amounts'])
    if (level==-1 and plans) or (level>=0 and not all(s in log for s in required)):
        raise ValueError(plans)
    if level<1 and 'SEM V1 ' in log or level<2 and 'SEM V2 ' in log or level<3 and 'SEM V3 ' in log:
        raise ValueError(plans)
    if guard:
        assert level==3 and ir.count(b'%typed.safe = icmp ule i64 %typed.n, ')==2
        ir = b'\n'.join(line.split(b', ')[0]+b', 16' if b'%typed.safe = icmp ule i64 %typed.n, ' in line else line
                        for line in ir.split(b'\n'))
    name = 'observe-'+stage+('-guard' if guard else '')
    key = obj(name,ir)
    image = OUT/(name+'.dylib')
    build.run('clang','-dynamiclib',OUT/(name+'.o'),'-o',image)
    func = ctypes.CDLL(str(image)).observe
    func.argtypes = [ctypes.c_char_p,ctypes.c_size_t]
    func.restype = ctypes.c_uint64
    rng = random.Random(574)
    count = 0
    for n in [*range(257),511,512,513,1023,1024,1025,65537]:
        for data in (rng.randbytes(n),bytes([255])*n,bytes(n)):
            got = func(data,n)
            if got!=model(data):
                raise ValueError((stage,n,got,model(data)))
            count += 1
    print(name,count,'matches',*plans,sep='\n',flush=True)
    return dict(observations=count,ir=key,plans=plans,source=digest(src),compiler=digest(compiler),script=digest(Path(__file__)))


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('stage',choices=['u3',*STAGES])
    parser.add_argument('--compiler',type=Path,default=ROOT/'target/release/clust')
    args = parser.parse_args()
    if not __debug__:
        parser.error('Enable assertions')
    data = check(args.compiler.resolve(),args.stage)
    if args.stage=='v3':
        data['fallback'] = check(args.compiler.resolve(),args.stage,True)
    (OUT/('observations-'+args.stage+'.json')).write_text(json.dumps(data,indent=2)+'\n')
