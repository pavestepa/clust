"""Recompute C9 summaries from the saved samples without invoking a compiler."""
import csv
import json
from math import comb
from statistics import median, mean, quantiles

from c9_measure import OUT, R, RC, ON, OFF, NAMES, read, order


def interval(a,b):
    # Distribution-free interval for the median paired ratio. For 12 pairs
    # the third and tenth order statistics give 96.14% nominal coverage.
    assert len(a)==len(b) and len(a)>=9
    ratios=sorted(x/y for x,y in zip(a,b))
    n=len(ratios)
    k=0
    while k<n//2 and 2*sum(comb(n,j) for j in range(k+1))/2**n<=.05:
        k+=1
    return median(ratios),ratios[k],ratios[-1-k]


def values(title, series, result):
    for name,x in series.items():
        low,mid,high=quantiles(x,n=4,method="inclusive")
        assert mid==median(x)
        prefix=title+"_"+name
        result[prefix]=mid
        result[prefix+"_q1"]=low
        result[prefix+"_q3"]=high
    for name in (R,RC,OFF):
        center,lo,hi=interval(series[ON],series[name])
        key=title+"_vs_"+name
        result[key]=center
        result[key+"_lo"]=lo
        result[key+"_hi"]=hi
        result[key+"_result"]="pass" if hi<=1 else "slower" if lo>1 else "inconclusive"


def summarize(suite):
    folder=OUT/suite
    spec=read(folder/"plan.json")
    records=[json.loads(line) for line in (folder/"samples.jsonl").read_text().splitlines()]
    assert len(records)==len(spec["tasks"])
    for i,record in enumerate(records):
        task=record["task"]
        assert task==spec["tasks"][i]
        if not record["valid"]:
            print("invalid",task["name"],task["command"],record["failure"])
            continue
        assert record["output"][0]==task["expected"]
        if task["golden"]:
            assert record["output"]==task["golden"]
        rows=record["samples"]
        assert len(rows)==spec["rounds"]
        for j,row in enumerate(rows):
            assert row["order"]==order(j,i)
            assert all(len(row["metrics"][name])==task["batch"] for name in NAMES)
        item=dict(suite=suite,name=task["name"],command=task["command"],status=task["expected"],
                  target=task["mode"],overflow=task["overflow"],input_bytes=task.get("tree_bytes",task["bytes"]),
                  rounds=len(rows),batch=task["batch"])
        for column,title,unit in [(0,"ms",1e6),(1,"MiB",2**20)]:
            # A batch unit is the mean of independent processes. Each RSS
            # sample is a peak for one process, never an aggregate of peaks.
            values(title,{name:[mean(v[column] for v in x["metrics"][name])/unit for x in rows]
                         for name in NAMES},item)
        item["joint"]=("pass" if item["ms_vs_R_hi"]<=1 and item["MiB_vs_R_hi"]<=1 else
                       "regression" if item["ms_vs_R_lo"]>1 or item["MiB_vs_R_lo"]>1 else "inconclusive")
        if item["status"]:
            item["joint"]="expected-refusal"
            for key in item:
                if key.endswith("_result"):
                    item[key]="expected-refusal"
        yield item


def projects():
    folder=OUT/"projects"
    spec=read(folder/"plan.json")
    for task in spec["tasks"]:
        key=task["name"]+("-edit" if task["edit"] else "-clean")
        record=read(folder/(key+".json"))
        assert record["task"]==task and len(record["samples"])==spec["rounds"]
        rows=record["samples"]
        names=spec["variants"]
        item=dict(project=key,rounds=len(rows))
        for i,row in enumerate(rows):
            assert row["order"]==[names[(j+i+1)%6] for j in spec["order"]]
        values("ms",{name:[x["build"][name]["metrics"][0]/1e6 for x in rows] for name in names},item)
        item["host_ceiling"]=item["ms_"+ON]/min(item["ms_"+OFF],item["ms_"+R])
        item["target_ratio"]=item["ms_"+ON]/item["ms_C-on/off"]
        for label in names:
            ref=record["warm"]["build"][label]
            sizes=[r["build"][label]["size"] for r in rows]
            item["bytes_"+label]=median(sizes)
            item["min_bytes_"+label]=min(sizes)
            item["max_bytes_"+label]=max(sizes)
            run=record["runtime"][ref["binary"]]
            assert len(run)==spec["rounds"]
            item["run_ms_"+label]=median(x[0] for x in run)/1e6
            item["run_MiB_"+label]=median(x[1] for x in run)/2**20
        yield item


def save(name,items):
    with (OUT/name).open("w",newline="") as stream:
        writer=csv.DictWriter(stream,fieldnames=items[0].keys(), lineterminator="\n")
        writer.writeheader()
        for item in items:
            writer.writerow({k:round(v,6) if isinstance(v,float) else v for k,v in item.items()})


def show(items):
    for x in items:
        if x["command"]=="emit-llvm" and x["suite"]=="focus":
            print(x["name"],x["status"],*[f'{x[m]:.3f}' for m in (
                  "ms_R","ms_R-checked","ms_C-on","ms_C-off","MiB_R","MiB_C-on","ms_vs_R",
                  "ms_vs_R_lo","ms_vs_R_hi","ms_vs_C-off_lo","ms_vs_C-off_hi")],x["joint"])
    for command in ("syntax","check","emit-llvm"):
        group=[x for x in items if x["suite"] in ("inventory","focus") and not x["name"].startswith("compiler/")
               and x["command"]==command and not x["status"]]
        print(command,len(group),{k:sum(r["joint"]==k for r in group) for k in ("pass","regression","inconclusive")})


if __name__=="__main__":
    items=[]
    for suite in ("focus","inventory","sweep","scale"):
        items.extend(summarize(suite))
    save("commands.csv",items)
    show(items)
    save("builds.csv",list(projects()))
    if (OUT/"ceiling/plan.json").exists():
        from c9_ceiling import tabulate
        save("ceiling.csv",list(tabulate()))
