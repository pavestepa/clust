"""Follow-up. Keep complete verified plans only along unique, non-loop call paths."""
import argparse
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import subprocess

import lab
import p7_map
import p8_check
import p9_build as build
import p9_measure as measure
import p9_verify as verify
from p9_profile import IR, OUT, ROOT, SITES, b, bench, c, m, r, sites

DEST=OUT/"cold"
WORK=ROOT/"cold"
MODULE=WORK/"driver.ll"
EXE=WORK/"driver"
PROBE=WORK/"probe"


def policy(entry):
    # This is a profitability filter. Every retained function has already
    # passed the broad plan's ownership and cleanup verifier in its entirety.
    incoming=defaultdict(list)
    for row in sites().values():
        incoming[row["target"]].append(row)
    assert not incoming[entry]
    reached={entry}
    while True:
        new={key for key,edges in incoming.items()
             if len(edges)==1 and edges[0]["function"] in reached and edges[0]["in_cycle"]=="0"}-reached
        if not new:
            break
        reached.update(new)
    data=c.read(OUT/"build.json")["verification"]
    keep=reached.intersection(data["changes"])
    assert keep and keep<set(data["changes"])
    return dict(entry=entry,sites=lab.sha(SITES),broad=lab.sha(OUT/"build.json"),
        reached=sorted(reached,key=int),changes={k:data["changes"][k] for k in keep},
        plans=[x for x in data["plans"] if x.startswith("P9 release ") and x.split()[2][1:] in keep])


def splice():
    # The envelope (function declarations, literals, helpers, metadata and
    # ordering) is identical. Never recombine fragments within a function.
    WORK.mkdir(exist_ok=True,parents=True)
    with IR.open("rb") as stream:
        exports=[line for line in stream if line.startswith(b"define ") and b" internal " not in line]
    assert len(exports)==1 and b"@clust_frontend(" in exports[0]
    with IR.open("rb") as stream:
        for line in stream:
            if line==exports[0]:
                body=[]
                for x in stream:
                    if x==b"}\n":
                        break
                    body.append(x)
                break
    entry,=re.findall(rb"call i32 @clust\.f(\d+)\(",b"".join(body))
    spec=policy(entry.decode())
    bodies={}
    with build.MODULE.open("rb") as stream:
        for line in stream:
            if not line.startswith(b"define "):
                continue
            match=p8_check.DECL.match(line)
            if match and match[1].decode() in spec["changes"]:
                lines=[line]
                for x in stream:
                    lines.append(x)
                    if x==b"}\n":
                        break
                bodies[match[1]]=b"".join(lines)
    with IR.open("rb") as stream,MODULE.open("wb") as out:
        for line in stream:
            match=p8_check.DECL.match(line) if line.startswith(b"define ") else None
            if match and match[1] in bodies:
                out.write(bodies.pop(match[1]))
                for x in stream:
                    if x==b"}\n":
                        break
            else:
                out.write(line)
    assert not bodies
    envelope,base=p8_check.partition(IR)
    header,candidate=p8_check.partition(MODULE)
    assert envelope==header and base.keys()==candidate.keys()
    changes={str(k):dict(original=base[k],candidate=candidate[k]) for k in base if base[k]!=candidate[k]}
    assert changes==spec["changes"]
    print("Selected",list(changes),len(spec["plans"]),"entries",flush=True)
    return spec


def assemble(probe):
    path=MODULE
    exe=PROBE if probe else EXE
    if probe:
        path=WORK/"probe.ll"
        with MODULE.open("rb") as stream,path.open("wb") as out:
            for line in stream:
                out.write(line.replace(b"@realloc(",b"@probe_realloc(").replace(b"@free(",b"@probe_free("))
    obj=exe.with_suffix(".o")
    with path.open("rb") as stream:
        subprocess.run(["clang","-x","ir","-O3","-c","-","-o",obj],stdin=stream,check=True,timeout=900)
    extra=[b.alloc.PROBE] if probe else []
    subprocess.run(["clang","-O2",c.BOOT/"io.c",*extra,obj,"-o",exe],check=True)
    if probe:
        path.unlink()


def receipt(filtered):
    return dict(policy=filtered,recipe=lab.sha(Path(__file__)),ir=c.digest(MODULE),
                ir_bytes=MODULE.stat().st_size,bytes=EXE.stat().st_size,
                binary=lab.sha(EXE),probe=lab.sha(PROBE),object=lab.sha(EXE.with_suffix(".o")))


def run():
    before=p7_map.freeze()
    assert c.read(OUT/"build.json")==build.receipt()
    if not (DEST/"build.json").exists():
        filtered=splice()
        with ThreadPoolExecutor(max_workers=2) as pool:
            list(pool.map(assemble,(False,True)))
        c.save(DEST/"build.json",receipt(filtered))
    info=c.read(DEST/"build.json")
    assert info==receipt(policy(info["policy"]["entry"]))
    plan=measure.spec(DEST,"cold")
    if (DEST/"plan.json").exists():
        assert plan==c.read(DEST/"plan.json")
    else:
        c.save(DEST/"plan.json",plan)
    paths=bench.paths()
    measure.check(EXE,DEST)
    measure.profile(paths,PROBE,DEST)
    measure.timed(paths,plan,EXE,DEST)
    assert before==p7_map.freeze() and info==receipt(policy(info["policy"]["entry"]))
    assert c.read(OUT/"build.json")==build.receipt()


def offline():
    info=c.read(DEST/"build.json")
    assert info["recipe"]==lab.sha(Path(__file__)) and info["policy"]==policy(info["policy"]["entry"])
    assert c.read(DEST/"checks.json")==dict(c.read(OUT/"checks.json"),build=lab.sha(DEST/"build.json"))
    ref=c.read(r.OUT/"allocations.json")
    broad=c.read(OUT/"allocations.json")
    narrow=c.read(DEST/"allocations.json")
    assert set(ref)==set(narrow)==set(broad)
    rows=[]
    for key,base in ref.items():
        row=narrow[key]
        assert dict(row,peak=base["peak"])==base and broad[key]["peak"]<=row["peak"]<=base["peak"]
        rows.append(dict(case=key,round=base["peak"],regions=broad[key]["peak"],cold=row["peak"],
                         saved=base["peak"]-row["peak"]))
    m.write_csv(DEST/"traffic.csv",rows)
    verify.timings(DEST,"cold")


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--offline",action="store_true")
    args=parser.parse_args()
    if not args.offline:
        with c.lock(wait=True):
            run()
    offline()
