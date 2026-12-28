"""Measure the two typed reductions separately inside the same application."""
import ctypes
from hashlib import sha256
import json
from pathlib import Path
import random
from statistics import median
import time

from observations import model
from semantic import OUT, build, digest, obj, paired
from symbolic import load


def compare():
    v2 = (OUT/'observe-v2.ll').read_bytes()
    v3 = (OUT/'observe-v3.ll').read_bytes()
    assert sha256(v2).hexdigest()==load('observations-v2')['ir']
    assert sha256(v3).hexdigest()==load('observations-v3')['ir']
    # Force just the unwanted paths through the original checked loop.
    guard = b'%typed.safe = icmp ule i64 %typed.n, '
    words, rows = guard+b'281479271743489', guard+b'4294967297'
    assert v3.count(guard)==2 and v3.count(words)==1 and v3.count(rows)==1
    modules = dict(v2=v2, fallback=v3.replace(words,guard+b'0').replace(rows,guard+b'0'),
                   words=v3.replace(rows,guard+b'0'), rows=v3.replace(words,guard+b'0'), v3=v3)
    result = dict(script=digest(Path(__file__)),modules={},sizes={})
    readers = {}
    for key,ir in modules.items():
        name = 'cost-'+key
        image = OUT/(name+'.dylib')
        checksum = obj(name,ir)
        build.run('clang','-dynamiclib',OUT/(name+'.o'),'-o',image)
        result['modules'][key] = dict(ir=checksum,assembly=digest(OUT/(name+'.s')),
                                      object_bytes=(OUT/(name+'.o')).stat().st_size)
        reader = ctypes.CDLL(str(image)).observe
        reader.argtypes = [ctypes.c_char_p,ctypes.c_size_t]
        reader.restype = ctypes.c_uint64
        readers[key] = reader
    modes = list(readers)
    for n,reps in [(31,8192),(257,4096),(4097,256),(65537,16)]:
        data = random.Random(901).randbytes(n)
        expected = model(data)
        samples = {key:[] for key in modes}
        for r in range(21):
            offset = r%len(modes)
            for i,key in enumerate(modes[offset:]+modes[:offset]):
                f = readers[key]
                start = time.monotonic_ns()
                total = sum(f(data,n) for _ in range(reps))
                ns = time.monotonic_ns()-start
                if total!=expected*reps:
                    raise ValueError((n,key,total))
                if r:
                    samples[key].append(dict(round=r,position=i,ns=ns))
        summary = {k:dict(us=round(median(t['ns'] for t in s)/reps/1000,5),
                          ratio=paired(samples['v2'],s)) for k,s in samples.items()}
        result['sizes'][n] = dict(reps=reps,sha256=sha256(data).hexdigest(),expected=expected,
                                  samples=samples,summary=summary)
        print(n,summary,flush=True)
    (OUT/'symbolic-cost.json').write_text(json.dumps(result,indent=2)+'\n')


if __name__=='__main__':
    if not __debug__:
        raise RuntimeError('Enable assertions')
    compare()
