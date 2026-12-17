"""Recompute the region results from saved logs without building the compiler."""
from itertools import combinations
from pathlib import Path
from statistics import median, mean, quantiles

import lab
from c9_summary import interval
import p9_build as build
import p9_controls
import p9_measure
import p9_peaks
from p9_profile import OUT, SRC, b, bench, c, m, r


def checks():
    receipt=c.read(OUT/"build.json")
    assert receipt["input"]==c.read(r.OUT/"plan.json")["build"]
    assert receipt["planner"]==lab.sha(SRC/"regions.rs") and receipt["recipe"]==lab.sha(Path(build.__file__))
    assert receipt["ir"]!=receipt["input"]["ir"] and receipt["binary"]!=receipt["input"]["binary"]
    data=receipt["verification"]
    original=c.read(b.OUT/"checks.json")
    assert data["functions"]==original["ir"]["functions"]
    changes=data["changes"]
    assert all(x["original"]!=x["candidate"] for x in changes.values())
    selected=[line.split() for line in data["plans"] if line.startswith("P9 release ")]
    assert {x[2][1:] for x in selected}==set(changes)
    assert len({(x[2],x[4],x[5]) for x in selected})==len(selected)
    assert not set(changes).intersection(original["ir"]["changes"])
    corpus=c.read(OUT/"checks.json")
    assert corpus["inventory"]==lab.sha(lab.HERE/"checkpoints/c7/inventory.json")
    assert corpus["build"]==lab.sha(OUT/"build.json")
    assert corpus["expected"]==original["corpus"]["expected"] and len(corpus["expected"])==109
    tests=c.read(OUT/"controls.json")
    cases=list(p9_controls.cases())
    assert len(tests)==len(cases)*2
    for name,text,admit,code in cases:
        for checks in ("on","off"):
            row=tests[name+"/"+checks]
            assert row["source"]==lab.digest(text.encode()) and row["status"]==code
            assert any(line.startswith("P9 release ") for line in row["plans"])==admit
            assert row["base"][:2]==row["candidate"][:2] and row["base"][3]==row["candidate"][3]==0
            if name in ("last-use","copied-element","panic-after"):
                assert row["base"][2]==3072 and row["candidate"][2]==2048
                left,right=("1024 ","0 ") if code else ("1024 3072","0 2048")
                assert row["before"].startswith(left) and row["after"].startswith(right)
                assert row["before"][len(left):]==row["after"][len(right):]
            else:
                assert row["base"]==row["candidate"] and row["before"]==row["after"]
            if name=="user-drop":
                assert len(row["after"].split())==130
            if name=="loan":
                assert row["plans"][0].startswith("P9 refused ")
    print(len(selected),"cleanup additions for",len({(x[2],x[5]) for x in selected}),"roots in",
          len(changes),"functions.",len(tests),"controls and",len(corpus["expected"]),"corpus cases.")


def snapshots():
    for arm in p9_measure.ARMS:
        p9_peaks.summarize(arm)
    before=c.read(r.OUT/"allocations.json")
    after=c.read(OUT/"allocations.json")
    assert set(before)==set(after) and len(after)==37
    rows=[]
    for key,left in before.items():
        right=after[key]
        assert dict(right,peak=left["peak"])==left and right["final"]==0 and 0<right["peak"]<=left["peak"]
        rows.append(dict(case=key,count=left["count"],requested=left["requested"],round=left["peak"],
                         regions=right["peak"],saved=left["peak"]-right["peak"],
                         change_pct=round(100*(right["peak"]/left["peak"]-1),5)))
    m.write_csv(OUT/"traffic.csv",rows)
    print("Smaller live peak in",sum(row["saved"]>0 for row in rows),"of",len(rows),"cases")


def timings(dest=OUT,candidate="regions"):
    plan=c.read(dest/"plan.json")
    assert plan==p9_measure.spec(dest,candidate) and set(plan["tasks"])==set(bench.TASKS)
    rows=[]
    for key in bench.TASKS:
        task=plan["tasks"][key]
        records=c.read(dest/"pairs"/(key.replace("/","-")+".json"))
        assert task["output"]==c.read(dest/"allocations.json")[key]["output"]
        assert len(records)==plan["rounds"]+1 and plan["rounds"]==10
        for obs,order in zip(records,[task["warmup"],*task["order"]]):
            assert obs["order"]==order and set(obs["metrics"])==set(order) and obs["output"]==task["output"]
            for batch in obs["metrics"].values():
                assert len(batch)==task["batch"]
                assert all(len(x)==4 and min(x)>=0 and min(x[:2])>0 for x in batch)
        row=dict(case=key)
        for pos,title,unit in [(1,"MiB",2**20),(0,"ms",1e6)]:
            series=[]
            for arm in ("round",candidate):
                values=[mean(x[pos] for x in sample["metrics"][arm])/unit for sample in records[1:]]
                q1,mid,q3=quantiles(values,n=4,method="inclusive")
                assert mid==median(values)
                for suffix,v in [("",mid),("_q1",q1),("_q3",q3)]:
                    row[title+"_"+arm+suffix]=round(v,6)
                series.append(values)
            center,lo,hi=interval(series[1],series[0])
            if key==bench.FULL and title=="MiB":
                ratios=[b/a for a,b in zip(*series)]
                leave_two=[median(sample) for sample in combinations(ratios,len(ratios)-2)]
                assert len(leave_two)==45
                print("RSS ratio range after omitting any two pairs",min(leave_two),max(leave_two))
            for suffix,v in [("ratio",center),("lower",lo),("upper",hi)]:
                row[title+"_"+suffix]=round(v,7)
            row[title+"_result"]="improved" if hi<1 else "regressed" if lo>1 else "inconclusive"
            row[title+"_lower_pairs"]=sum(b<a for a,b in zip(*series))
        rows.append(row)
        print(key,*(row[k] for k in ("MiB_ratio","MiB_result","ms_ratio","ms_result")))
    m.write_csv(dest/"summary.csv",rows)


if __name__=="__main__":
    checks()
    snapshots()
    timings()
