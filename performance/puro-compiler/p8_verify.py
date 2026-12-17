"""Offline reconciliation of P8 logs, counter totals and paired timing intervals."""
import csv
from statistics import median, mean, quantiles

import c9_measure as c
from c9_summary import interval
import lab
import p7_measure as m
import p8_build as b
import p8_controls
import p8_measure as bench


def validate():
    build=c.read(b.OUT/"build.json")
    spec=c.read(b.OUT/"plan.json")
    tests=c.read(b.OUT/"controls.json")
    checks=c.read(b.OUT/"checks.json")
    old=c.read(lab.HERE/"checkpoints/c8/build.json")
    assert checks["build"]==spec["build"]==lab.sha(b.OUT/"build.json")
    assert spec["baseline"]==lab.sha(m.BASE/"p7/totals.json")
    assert spec["inputs"]==c.read(m.BASE/"p7/plan.json")["inputs"]
    assert spec["rounds"]==bench.ROUNDS and set(spec["tasks"])==set(bench.TASKS)
    assert spec["flags"]==build["flags"]==b.FLAGS and spec["target"]=="optimize"
    assert spec["base"]==lab.BASE and build["inputs"]==b.inputs()
    assert build["probe"]==lab.sha(b.alloc.PROBE)
    assert set(build["probes"])==set(b.MODES[1:])
    for name in ("ir","binary","object"):
        assert build["variants"]["base"][name]==old["stages"][c.ON][name]
        assert len({build["variants"][k][name] for k in b.MODES})==len(b.MODES)
    corpus=checks["corpus"]
    inventory=lab.HERE/"checkpoints/c7/inventory.json"
    assert corpus["inventory"]==lab.sha(inventory)
    control=c.read(inventory)
    assert set(corpus["expected"])==set(control) and len(control)==109
    assert corpus["variants"]==list(b.MODES)
    assert sum(o[0]==0 for o in corpus["expected"].values())==101
    for name,obs in corpus["expected"].items():
        ref=control[name]["observations"]["on"]["optimize"]
        assert obs[1:]==[ref["reference_ir"],ref["stderr"]]
    edits=checks["ir"]["changes"]
    assert set(edits)=={line.split()[2][1:] for line in build["plans"] if line.startswith("P8 both ")}
    assert all(v["original"]!=v["candidate"] for v in edits.values())
    cases=list(p8_controls.cases())
    assert len(tests)==2*len(cases)
    for name,text,flags,code,fail in cases:
        for overflow in ("on","off"):
            row=tests[name+"/"+overflow]
            assert row["plans"]==flags and row["source"]==lab.digest(text.encode())
            assert row["status"]==code and row["base"][-1]==row["candidate"][-1]==0
            assert row["candidate"][1]==int(bool(fail))
            if name in ("positive","length-4096"):
                assert row["candidate"][0]<row["base"][0]
            if name in ("length-0","length-4097","changing-length","escape","different-element"):
                assert row["candidate"]==row["base"]
    print("Validated",len(tests),"controls and",len(control)*len(b.MODES),"compiler outputs")
    return spec


def allocations():
    data=c.read(b.OUT/"allocations.json")
    base=c.read(m.BASE/"p7/totals.json")
    assert set(data)==set(b.MODES[1:]) and data["bulk"]==base
    assert len(base)==37 and all(set(x)==set(base) for x in data.values())
    # For this frozen workload the two transformations affect disjoint sites.
    # Check additivity separately for every row, then reconcile the growth
    # reduction with the original MIR counters independently of the pilot.
    with (m.BASE/"p7/hotspots.csv").open(newline="") as src:
        peaks=[r for r in csv.DictReader(src) if r["case"]==bench.FULL and r["rank"]=="1"]
    assert len(peaks)==1
    push=peaks[0]
    assert push["expression"]=="next.slots.push(value)"
    before,after=base[bench.FULL],data["reserve"][bench.FULL]
    assert before["count"]-after["count"]==int(push["resizes"])
    assert before["requested"]-after["requested"]==int(push["requested"])-int(push["calls"])*8
    result=[]
    for name,ref in base.items():
        for key in ("count","requested"):
            assert ref[key]+data["both"][name][key]==data["reserve"][name][key]+data["reuse"][name][key]
        for mode,group in data.items():
            row=group[name]
            assert row["output"]==ref["output"] and row["final"]==0
            assert row["count"]>0 and 0<row["peak"]<=row["requested"]
            values=dict(case=name,mode=mode)
            for key in ("count","requested","peak"):
                values["base_"+key]=ref[key]
                values[key]=row[key]
                values[key+"_change_pct"]=round(100*(row[key]/ref[key]-1),5)
            result.append(values)
            if name==bench.FULL:
                print(mode,values)
    m.write_csv(b.OUT/"traffic.csv",result)


def summarize(spec):
    results=[]
    for i,key in enumerate(bench.TASKS):
        task=spec["tasks"][key]
        path=b.OUT/"pairs"/(key.replace("/","-")+".json")
        rows=c.read(path)
        assert len(rows)==bench.ROUNDS+1
        assert task["output"]==c.read(m.BASE/"p7/totals.json")[key]["output"]
        assert task["order"]==[bench.order(j+2*i,key) for j in range(bench.ROUNDS)]
        assert task["warmup"]==bench.order(0,key)
        assert task["batch"]==(3 if key.endswith("syntax") else 1)
        for record,order in zip(rows,[task["warmup"],*task["order"]]):
            assert record["order"]==order and set(record["metrics"])==set(order)
            assert record["output"]==task["output"]
            for batch in record["metrics"].values():
                assert len(batch)==task["batch"]
                assert all(len(x)==4 and min(x)>=0 and min(x[:2])>0 for x in batch)
        comparisons=[(k,"base") for k in task["warmup"] if k!="base"]
        if key!=bench.FULL:
            comparisons+=[("reuse","bulk"),("both","reserve"),("both","reuse")]
        for candidate,baseline in comparisons:
            row=dict(case=key,candidate=candidate,baseline=baseline,rounds=bench.ROUNDS)
            for pos,metric,unit in [(0,"ms",1e6),(1,"MiB",2**20)]:
                series=[]
                for name,mode in [("candidate",candidate),("baseline",baseline)]:
                    samples=[mean(x[pos] for x in obs["metrics"][mode])/unit for obs in rows[1:]]
                    lo,mid,hi=quantiles(samples,n=4,method="inclusive")
                    assert mid==median(samples)
                    for suffix,value in [("_q1",lo),("",mid),("_q3",hi)]:
                        row[metric+"_"+name+suffix]=round(value,6)
                    series.append(samples)
                center,lo,hi=interval(*series)
                row[metric+"_ratio"]=round(center,7)
                row[metric+"_lower"]=round(lo,7)
                row[metric+"_upper"]=round(hi,7)
                row[metric+"_result"]="improved" if hi<1 else "regressed" if lo>1 else "inconclusive"
            results.append(row)
            if candidate=="both" and baseline=="base":
                print(key,*(row[k] for k in ("ms_baseline","ms_candidate","ms_ratio","ms_lower","ms_upper",
                    "MiB_baseline","MiB_candidate","MiB_ratio","MiB_lower","MiB_upper")))
    m.write_csv(b.OUT/"summary.csv",results)


if __name__=="__main__":
    spec=validate()
    allocations()
    summarize(spec)
