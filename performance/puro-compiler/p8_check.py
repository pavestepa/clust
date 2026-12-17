"""Check the code generation boundary and the frozen C7 compiler workloads."""
import hashlib
import re

import c6_compare
import c9_measure as c
import lab
import p8_build as b

DECL = re.compile(rb"define .*? @clust\.f(\d+)\(")


def partition(path):
    # Hash function bodies separately. Keep every other line, boundaries,
    # ordering, helper declarations, literals and fault sites in the envelope.
    envelope=hashlib.sha256()
    bodies={}
    current=None
    with path.open("rb") as stream:
        for line in stream:
            if current is None:
                m=DECL.match(line) if line.startswith(b"define ") else None
                envelope.update(line)
                if m:
                    current=int(m[1])
                    assert current not in bodies
                    h=hashlib.sha256()
            else:
                h.update(line)
                if line==b"}\n":
                    bodies[current]=h.hexdigest()
                    current=None
    assert current is None and bodies
    return envelope.hexdigest(),bodies


def compare():
    sites={}
    logs=(b.IR/"plans.log").read_text().splitlines()
    for line in logs:
        _,mode,func,_=line.split(maxsplit=3)
        pc=int(func[1:])
        assert pc not in sites.setdefault(mode,set())
        sites[mode].add(pc)
    assert sites["bulk"]<sites["reuse"] and sites["reserve"].isdisjoint(sites["reuse"])
    assert sites["both"]==sites["reuse"]|sites["reserve"]
    common,base=partition(b.IR/"base.ll")
    hashes={}
    for mode in b.MODES[1:]:
        envelope,funcs=partition(b.IR/(mode+".ll"))
        assert envelope==common and funcs.keys()==base.keys()
        changed={i for i in base if base[i]!=funcs[i]}
        assert changed==sites[mode],(mode,changed,sites[mode])
        for i in changed:
            assert hashes.setdefault(i,funcs[i])==funcs[i]
    return dict(envelope=common,functions=len(base),changes={str(i):dict(original=base[i],candidate=h)
        for i,h in hashes.items()})


def corpus():
    source=lab.HERE/"checkpoints/c7/inventory.json"
    records=c.read(source)
    env=c.env("optimize")
    env["PATH"]=str(c.BOOT/"no-external-tools")
    result={}
    for key,path,status in c6_compare.sources():
        assert records[key]["source"]==lab.sha(path)
        golden=records[key]["observations"]["on"]["optimize"]
        expected=[status,golden["reference_ir"],golden["stderr"]]
        for mode in b.MODES:
            _,obs=c.run([b.binary(mode),"emit-llvm",path,*b.FLAGS],env)
            assert obs==expected,(mode,key,obs,expected)
        result[key]=expected
    assert len(result)==109 and sum(obs[0]==0 for obs in result.values())==101
    print(len(result),"inputs per compiler",flush=True)
    return dict(inventory=lab.sha(source),expected=result,variants=list(b.MODES))


if __name__=="__main__":
    with c.lock():
        ir=compare()
        print(ir,flush=True)
        c.save(b.OUT/"checks.json",dict(build=lab.sha(b.OUT/"build.json"),ir=ir,corpus=corpus()))
