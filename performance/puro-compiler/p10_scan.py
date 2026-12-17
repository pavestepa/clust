"""Collect field equality and live vector layout at the P8 emission boundary."""
import p9_measure as mm
from p10_build import *


def collect():
    ref=frozen()
    receipt=c.read(ROOT/"scan.json")
    assert receipt["parent"]==ref and receipt["object"]==lab.sha(ROOT/"scan.o")
    assert receipt["sites"]==lab.sha(SITES)
    link(ROOT/"scan.o",ROOT/"scan",SRC/"scan.c")
    results={}
    refs=c.read(r.OUT/"allocations.json")
    for key,path in bench.paths().items():
        if not key.endswith("/emit-llvm"):
            continue
        _,obs,_,err=mm.observe(ROOT/"scan",key,path,True)
        assert obs[:2]==[0,refs[key]["output"]],(key,obs,err[-320:])
        results[key]=dict(output=obs[1],lines=err.decode().splitlines())
        print(key,results[key]["lines"][0],flush=True)
    assert frozen()==ref
    c.save(OUT/"scan.json",dict(**receipt,binary=lab.sha(ROOT/"scan"),counter=lab.sha(SRC/"scan.c"),
                                layout=lab.sha(SRC/"layout.h"),
                                cases=results))


if __name__=="__main__":
    with c.lock():
        collect()
