"""Separate the layout effect from P9 through two matched comparisons per round."""
import c6_compare
import p9_measure as mm
import p10_share as share
from p10_build import *

BINS={"round":BASE,"shared":ROOT/"round/driver","cold":share.cold.EXE,"both":ROOT/"cold/driver"}
COMPARISONS=(("round","shared"),("cold","both"))
ARMS=list(BINS)
ORDERS=[[ARMS[i] for i in seq[::direction]] for seq in
        ((0,1,2,3),(1,3,0,2),(2,0,3,1),(3,2,1,0),(0,2,1,3)) for direction in (1,-1)]


def spec():
    ctrl=c.read(r.OUT/"allocations.json")
    return dict(build=lab.sha(OUT/"build.json"),scan=lab.sha(OUT/"scan.json"),
        workloads=lab.sha(b.OUT/"plan.json"),flags=b.FLAGS,target="optimize",rounds=len(ORDERS),
        primary="rss_bytes",secondary=["peak","elapsed_ns","count","requested"],
        fields=["elapsed_ns","rss_bytes","user_ns","system_ns"],warmup=ARMS,orders=ORDERS,
        tasks={k:v["output"] for k,v in ctrl.items() if k.endswith("/emit-llvm")})


def verify():
    bench.verify_build()
    info=c.read(OUT/"build.json")
    assert info==share.receipt()
    assert lab.sha(BINS["round"])==info["variants"]["round"]["base"]
    assert lab.sha(BINS["cold"])==info["variants"]["cold"]["base"]
    assert lab.sha(BINS["shared"])==info["variants"]["round"]["binary"]
    assert lab.sha(BINS["both"])==info["variants"]["cold"]["binary"]


def corpus():
    source=lab.HERE/"checkpoints/c7/inventory.json"
    inv=c.read(source)
    control=c.read(b.OUT/"checks.json")["corpus"]
    assert lab.sha(source)==control["inventory"]
    results={}
    for key,path,status in c6_compare.sources():
        assert inv[key]["source"]==lab.sha(path)
        for _,label in COMPARISONS:
            _,obs=mm.observe(BINS[label],"emit-llvm",path)
            assert obs[0]==status and obs==control["expected"][key],(label,key,obs)
            assert results.setdefault(key,obs)==obs
    assert results==control["expected"] and len(results)==109
    c.save(OUT/"checks.json",dict(inventory=lab.sha(source),expected=results,build=lab.sha(OUT/"build.json"),
        arms=[name for _,name in COMPARISONS]))
    print("C7 corpus",len(results),"per variant",flush=True)


def admissions(key,scans):
    if key not in scans:
        assert not key.endswith("/emit-llvm")
        return [0,0]
    rows=[list(map(int,x.split()[1:])) for x in scans[key]["lines"] if x.startswith("G ")]
    return [len(rows),sum(x[1] for x in rows)]


def profile(paths):
    scans=c.read(OUT/"scan.json")["cases"]
    data={}
    for parent,label in COMPARISONS:
        folder=r.OUT if parent=="round" else share.cold.DEST
        baseline=c.read(folder/"allocations.json")
        data[label]={}
        for key,path in paths.items():
            _,obs,_,err=mm.observe(BINS[label].with_name("probe"),key,path,True)
            assert obs[:2]==[0,baseline[key]["output"]] and len(err.splitlines())==2,(key,obs,err[:200])
            stats,guard=sorted(err.decode().splitlines())
            count,total,peak,final=map(int,stats.split())
            tag,seen,matched=guard.split()
            assert tag=="P10" and [int(seen),int(matched)]==admissions(key,scans),(key,guard)
            row=dict(count=count,requested=total,peak=peak,final=final,output=obs[1])
            assert dict(row,peak=baseline[key]["peak"])==baseline[key] and final==0
            assert 0<peak<=baseline[key]["peak"] and (int(matched) or row==baseline[key])
            data[label][key]=dict(**row,seen=int(seen),matched=int(matched))
            if key.endswith("emit-llvm"):
                print(label,key,guard,baseline[key]["peak"],peak,flush=True)
    c.save(OUT/"allocations.json",data)


def timed(paths,plan):
    for key,output in plan["tasks"].items():
        dest=OUT/"pairs"/(key.replace("/","-")+".json")
        rows=c.read(dest) if dest.exists() else []
        for j,order in enumerate([plan["warmup"],*plan["orders"]]):
            if j<len(rows):
                assert rows[j]["order"]==order and rows[j]["output"]==output
                continue
            metrics={}
            for arm in order:
                values,obs=mm.observe(BINS[arm],key,paths[key])
                assert obs==[0,output,lab.digest(b"")],(key,arm,obs)
                metrics[arm]=values
            rows.append(dict(metrics=metrics,order=order,output=output))
            c.save(dest,rows)
            if j==plan["rounds"] or key==bench.FULL:
                print(key,j,*(f"{k} {v[0]/1e6:.2f}ms {v[1]/2**20:.2f}MiB" for k,v in metrics.items()),flush=True)


def main():
    verify()
    plan=spec()
    if (OUT/"plan.json").exists():
        assert c.read(OUT/"plan.json")==plan
    else:
        c.save(OUT/"plan.json",plan)
    paths=bench.paths()
    corpus()
    profile(paths)
    import p10_fault
    p10_fault.controls()
    timed(paths,plan)
    verify()
    assert plan==spec()


if __name__=="__main__":
    with c.lock(wait=True):
        main()
