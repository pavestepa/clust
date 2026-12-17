"""Frozen source, uninstrumented pairs and separate allocation probes for P8."""
from pathlib import Path
import os
import platform
import subprocess

import lab
import c9_measure as c
import p7_map
import p7_measure as m
import p8_build as b

FULL="compiler/full/emit-llvm"
TASKS=("todo-pg/check","todo-http/check","compiler/cursor_test/check","database/check",
       "graph/check","router/renamed/check","router/reordered/check","todo-pg/emit-llvm",
       "todo-http/emit-llvm","todo-pg/syntax",FULL)
ROUNDS=10
ORDER=(0,1,4,2,3)


def order(index,key):
    if key==FULL:
        return ["base","both"][::1 if index%2==0 else -1]
    row=[b.MODES[(i+index//2)%5] for i in ORDER]
    return row if index%2==0 else row[::-1]


def verify_build():
    info=c.read(b.OUT/"build.json")
    assert b.inputs()==info["inputs"] and lab.sha(b.HOST)==info["host"]
    assert lab.sha(c.BOOT/"build.json")==info["c8"] and lab.sha(b.alloc.PROBE)==info["probe"]
    for mode in b.MODES:
        spec=info["variants"][mode]
        assert lab.sha(b.binary(mode))==spec["binary"]
        assert lab.sha(b.binary(mode).with_suffix(".o"))==spec["object"]
        assert c.digest(b.IR/(mode+".ll"))==spec["ir"]
        if mode!="base":
            assert lab.sha(b.ROOT/mode/"probe")==info["probes"][mode]


def paths():
    roots={key:path for key,path,_ in m.pinned()}
    roots[FULL]=b.SOURCE
    return roots


def suite():
    totals=c.read(m.BASE/"p7/totals.json")
    inputs=c.read(m.BASE/"p7/plan.json")["inputs"]
    roots=paths()
    assert set(roots)==set(totals)==set(inputs)
    assert all(lab.sha(path)==inputs[k] for k,path in roots.items())
    tasks={}
    for i,key in enumerate(TASKS):
        tasks[key]=dict(order=[order(j+2*i,key) for j in range(ROUNDS)],
            warmup=order(0,key),batch=3 if key.endswith("syntax") else 1,
            output=totals[key]["output"],bytes=roots[key].stat().st_size)
    return dict(tasks=tasks,rounds=ROUNDS,flags=b.FLAGS,target="optimize",inputs=inputs,
        primary="elapsed_ns",secondary=["rss_bytes","requests","requested","peak"],
        fields=["elapsed_ns","rss_bytes","user_ns","system_ns"],build=lab.sha(b.OUT/"build.json"),
        baseline=lab.sha(m.BASE/"p7/totals.json"),platform=platform.platform(),cpu=platform.machine(),
        logical_cpus=os.cpu_count(),python=platform.python_version(),base=lab.BASE,
        tools={k:subprocess.check_output([k,flag],text=True).strip() for k,flag in (
            ("cargo","-V"),("rustc","-Vv"),("clang","--version"))})


def observe(key,path,mode,probe=False):
    env=c.env("optimize")
    env["PATH"]=str(c.BOOT/"no-external-tools")
    exe=b.ROOT/mode/"probe" if probe else b.binary(mode)
    args=[exe,key.split("/")[-1],path,*b.FLAGS]
    return c.run(args,env,cwd=c.BOOT if key==FULL else lab.REFERENCE,timeout=900,capture=probe)


def profile(roots):
    dest=b.OUT/"allocations.json"
    baseline=c.read(m.BASE/"p7/totals.json")
    records=c.read(dest) if dest.exists() else {}
    for mode in b.MODES[1:]:
        data=records.setdefault(mode,{})
        for key,path in roots.items():
            if key in data:
                continue
            _,obs,_,err=observe(key,path,mode,True)
            assert obs[:2]==[0,baseline[key]["output"]] and len(err.splitlines())==1,(mode,key,obs,err[:200])
            count,total,peak,final=map(int,err.split())
            assert final==0 and 0<peak<=total and count>0
            data[key]=dict(count=count,requested=total,peak=peak,final=final,output=obs[1])
            if mode=="bulk":
                assert data[key]==baseline[key],(mode,key,data[key],baseline[key])
            c.save(dest,records)
        print("probe",mode,data[FULL],flush=True)


def timed(roots,spec):
    for key in TASKS:
        task=spec["tasks"][key]
        path=b.OUT/"pairs"/(key.replace("/","-")+".json")
        rows=c.read(path) if path.exists() else []
        for j,sequence in enumerate([task["warmup"],*task["order"]]):
            if j<len(rows):
                assert rows[j]["order"]==sequence
                continue
            metrics={}
            for mode in sequence:
                metrics[mode]=[]
                for _ in range(task["batch"]):
                    values,result=observe(key,roots[key],mode)
                    assert result==[0,task["output"],lab.digest(b"")],(mode,key,result)
                    metrics[mode].append(values)
            rows.append(dict(order=sequence,metrics=metrics,output=task["output"]))
            c.save(path,rows)
            if j==ROUNDS or key==FULL:
                print("timed",key,j,{k:round(v[0][0]/1e6,2) for k,v in metrics.items()},flush=True)


def main():
    before=p7_map.freeze()
    verify_build()
    plan=b.OUT/"plan.json"
    spec=suite()
    if plan.exists():
        assert c.read(plan)==spec
    else:
        c.save(plan,spec)
    roots=paths()
    profile(roots)
    timed(roots,spec)
    verify_build()
    assert before==p7_map.freeze() and spec==suite()


if __name__=="__main__":
    with c.lock():
        main()
