"""Compare stamped early release with the rounded P8 control on matched inputs."""
import c6_compare
import lab
import p7_map
import p9_build as build
import p9_peaks
from p9_profile import BASE, OUT, b, bench, c, r

ARMS=["round","regions"]


def spec(dest=OUT, candidate="regions"):
    arms=["round",candidate]
    orders=[arms,arms[::-1]]*5
    ref=c.read(b.OUT/"plan.json")
    return dict(build=lab.sha(dest/"build.json"),parent=lab.sha(r.OUT/"plan.json"),
        workloads=lab.sha(b.OUT/"plan.json"),flags=b.FLAGS,target="optimize",
        primary="rss_bytes",secondary=["peak","elapsed_ns","count","requested"],
        tasks={k:dict(warmup=arms,order=orders,batch=v["batch"],output=v["output"])
               for k,v in ref["tasks"].items()},fields=ref["fields"],rounds=len(orders))


def observe(exe,key,path,capture=False):
    env=dict(c.env("optimize"),PATH=str(c.BOOT/"no-external-tools"))
    return c.run([exe,key.split("/")[-1],path,*b.FLAGS],env,
                 cwd=c.BOOT if key==bench.FULL else lab.REFERENCE,timeout=900,capture=capture)


def check(exe=build.EXE,dest=OUT):
    control=c.read(b.OUT/"checks.json")["corpus"]
    source=lab.HERE/"checkpoints/c7/inventory.json"
    assert lab.sha(source)==control["inventory"]
    inventory=c.read(source)
    result={}
    for key,path,status in c6_compare.sources():
        assert lab.sha(path)==inventory[key]["source"]
        _,obs=observe(exe,"emit-llvm",path)
        assert obs==control["expected"][key] and obs[0]==status,(key,obs)
        result[key]=obs
    assert result==control["expected"] and len(result)==109
    c.save(dest/"checks.json",dict(inventory=lab.sha(source),expected=result,build=lab.sha(dest/"build.json")))
    print("C7 corpus",len(result),flush=True)


def profile(paths,probe=build.PROBE,dest=OUT):
    ref=c.read(r.OUT/"allocations.json")
    data={}
    for key,path in paths.items():
        _,obs,_,err=observe(probe,key,path,True)
        assert obs[:2]==[0,ref[key]["output"]] and len(err.splitlines())==1,(key,err[:100])
        count,total,peak,final=map(int,err.split())
        data[key]=dict(count=count,requested=total,peak=peak,final=final,output=obs[1])
        assert dict(data[key],peak=ref[key]["peak"])==ref[key],(key,data[key])
        assert 0<peak<=ref[key]["peak"] and final==0
        print("peak",key,ref[key]["peak"],peak,flush=True)
    c.save(dest/"allocations.json",data)


def timed(paths,plan,exe=build.EXE,dest=OUT):
    for key in bench.TASKS:
        task=plan["tasks"][key]
        path=dest/"pairs"/(key.replace("/","-")+".json")
        rows=c.read(path) if path.exists() else []
        for j,order in enumerate([task["warmup"],*task["order"]]):
            if j<len(rows):
                assert rows[j]["order"]==order and rows[j]["output"]==task["output"]
                continue
            metrics={}
            for arm in order:
                metrics[arm]=[]
                for _ in range(task["batch"]):
                    values,result=observe(BASE if arm=="round" else exe,key,paths[key])
                    assert result==[0,task["output"],lab.digest(b"")],(arm,key,result)
                    metrics[arm].append(values)
            rows.append(dict(order=order,metrics=metrics,output=task["output"]))
            c.save(path,rows)
            if j==plan["rounds"] or key==bench.FULL:
                print(key,j,*(f"{arm} {v[0][0]/1e6:.2f}ms {v[0][1]/2**20:.2f}MiB"
                              for arm,v in metrics.items()),flush=True)


def main():
    before=p7_map.freeze()
    bench.verify_build()
    assert c.read(OUT/"build.json")==build.receipt()
    plan=spec()
    if (OUT/"plan.json").exists():
        assert c.read(OUT/"plan.json")==plan
    else:
        c.save(OUT/"plan.json",plan)
    paths=bench.paths()
    check()
    profile(paths)
    if not (OUT/"regions-snapshots.json").exists():
        p9_peaks.collect("regions")
    for arm in ARMS:
        p9_peaks.summarize(arm)
    timed(paths,plan)
    assert c.read(OUT/"build.json")==build.receipt()
    assert before==p7_map.freeze() and spec()==plan


if __name__=="__main__":
    with c.lock(wait=True):
        main()
