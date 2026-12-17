"""Reconcile P10 field scans, ownership decisions, fault controls and paired timings."""
from itertools import combinations
from pathlib import Path
from statistics import median, quantiles

from c9_summary import interval
import lab
import p9_peaks
import p9_profile as p
import p10_curve
import p10_fault
import p10_measure as mm
import p10_share as share
from p10_build import OUT, SRC, SITES, b, bench, c, m, r

WIDTH={"graphs":288,"blocks":288,"locals":144,"args":144,"children":144,"ends":8,
       "parents":8,"construction":1,"owners":8,"fields":8,"parameters":8,"scopes":32,"loops":32}
GRAPH_FIELDS="id same blocks_equal locals_equal checked_blocks physical_blocks changed_pairs checked_locals physical_locals block_bytes local_bytes".split()
VOLUME_FIELDS="vectors length capacity used reserved empty one two three four larger".split()


def scan():
    raw=c.read(OUT/"scan.json")
    assert raw["parent"]==c.read(r.OUT/"plan.json")["build"]
    assert raw["sites"]==lab.sha(SITES) and raw["counter"]==lab.sha(SRC/"scan.c")
    assert raw["layout"]==lab.sha(SRC/"layout.h")
    outputs=mm.spec()["tasks"]
    assert set(raw["cases"])==set(outputs) and len(outputs)==13
    fields,volumes,graphs,cases=[],[],[],[]
    for key,case in raw["cases"].items():
        assert case["output"]==outputs[key]
        first,*lines=case["lines"]
        tag,flag,count=first.split()
        physical,n=int(flag),int(count)
        assert tag=="P" and physical in (0,1) and n>0
        pairs=[]
        attrs={}
        sizes={}
        for line in lines:
            tag,*words=line.split()
            if tag=="F":
                name,compared,changed=words
                a,z=int(compared),int(changed)
                assert physical and name not in attrs and 0<=z<=a
                attrs[name]=(a,z)
                fields.append(dict(case=key,field=name,compared=a,different=z,
                                   changed_pct=round(100*z/a,6) if a else ""))
            elif tag=="G":
                values=list(map(int,words))
                assert len(values)==len(GRAPH_FIELDS) and min(values)>=0
                x=dict(zip(GRAPH_FIELDS,values))
                assert x["id"]==len(pairs) and set(values[1:4])<={0,1}
                assert not x["same"] or x["blocks_equal"] and x["locals_equal"]
                assert x["changed_pairs"]<=min(x["checked_blocks"],x["physical_blocks"])
                if x["blocks_equal"]:
                    assert x["checked_blocks"]==x["physical_blocks"] and not x["changed_pairs"]
                if x["locals_equal"]:
                    assert x["checked_locals"]==x["physical_locals"]
                pairs.append(x)
                graphs.append(dict(case=key,**x))
            else:
                assert tag=="V"
                side=int(words[0])
                field=words[1]
                nums=list(map(int,words[2:]))
                assert 0<=side<=physical and field in WIDTH and (side,field) not in sizes
                assert len(nums)==len(VOLUME_FIELDS) and min(nums)>=0
                row=dict(zip(VOLUME_FIELDS,nums))
                assert row["length"]<=row["capacity"] and row["vectors"]==sum(nums[5:])
                assert row["used"]==row["length"]*WIDTH[field]
                assert row["reserved"]==row["capacity"]*WIDTH[field]
                assert sum(i*x for i,x in enumerate(nums[5:]))<=row["length"]
                sizes[side,field]=row
                volumes.append(dict(case=key,side=("checked","physical")[side],field=field,**row,
                                    unused=row["reserved"]-row["used"]))
        assert len(pairs)==physical*n and len(sizes)==len(WIDTH)*(1+physical)
        for side in range(physical+1):
            assert sizes[side,"graphs"]["length"]==n
            assert sizes[side,"blocks"]["vectors"]==sizes[side,"locals"]["vectors"]==n
            assert sizes[side,"ends"]["vectors"]==sizes[side,"args"]["vectors"]==sizes[side,"blocks"]["length"]
            assert sizes[side,"children"]["vectors"]==sum(sizes[side,k]["length"] for k in ("blocks","args","locals","children"))
            if physical:
                for t in ("blocks","locals"):
                    assert sizes[side,t]["length"]==sum(x[("checked_","physical_")[side]+t] for x in pairs)
        shared=sum(x["same"] for x in pairs)
        common=sum(min(x["checked_blocks"],x["physical_blocks"]) for x in pairs)
        different=sum(x["changed_pairs"] for x in pairs)
        duplicate=sum((x["block_bytes"]+x["local_bytes"])*x["same"] for x in pairs)
        if physical:
            assert attrs["graph.all"]==(n,n-shared) and attrs["block.all"]==(common,different)
            assert all(attrs["graph."+t][1]==n-sum(x[t+"_equal"] for x in pairs) for t in ("blocks","locals"))
            assert sum(x["block_bytes"]+x["local_bytes"] for x in pairs)==sum(
                sizes[1,t]["reserved"] for t in ("blocks","ends","args","children","locals"))
        def total(side,field):
            return sum(row[field] for (s,_),row in sizes.items() if s==side)
        cases.append(dict(case=key,functions=n,physical=physical,compared=len(pairs),equal=shared,
            different=len(pairs)-shared,paired_blocks=common,changed_pairs=different,
            checked_only=sizes[0,"blocks"]["length"]-common if physical else 0,
            physical_only=sizes[1,"blocks"]["length"]-common if physical else 0,
            checked_used=total(0,"used"),checked_reserved=total(0,"reserved"),
            physical_used=total(1,"used"),physical_reserved=total(1,"reserved"),
            equal_block_and_local_bytes=duplicate))
    for name,rows in [("cases",cases),("fields",fields),("graphs",graphs),("vectors",volumes)]:
        m.write_csv(OUT/(name+".csv"),rows)
    print("Graph pairs",sum(x["compared"] for x in cases),"equal",sum(x["equal"] for x in cases))
    return raw["cases"]


def checks(scans):
    info=c.read(OUT/"build.json")
    expected=c.read(b.OUT/"checks.json")["corpus"]
    inputs=info["inputs"]
    assert inputs["parent"]==lab.sha(r.OUT/"plan.json") and inputs["sites"]==lab.sha(SITES)
    assert inputs["guard"]==lab.sha(SRC/"share.c") and inputs["layout"]==lab.sha(SRC/"layout.h")
    assert inputs["recipe"]==lab.sha(Path(share.__file__)) and inputs["probe"]==lab.sha(b.alloc.PROBE)
    assert inputs["cold"]==lab.sha(share.cold.DEST/"build.json") and info["parents"]==share.PINNED
    assert len({x["binary"] for x in info["variants"].values()})==2
    checks=c.read(OUT/"checks.json")
    assert checks["build"]==lab.sha(OUT/"build.json") and checks["arms"]==["shared","both"]
    assert checks["inventory"]==expected["inventory"]==lab.sha(lab.HERE/"checkpoints/c7/inventory.json")
    assert checks["expected"]==expected["expected"] and len(checks["expected"])==109
    assert sum(x[0]==0 for x in checks["expected"].values())==101
    totals=c.read(OUT/"allocations.json")
    cases=[]
    for parent,label in mm.COMPARISONS:
        folder=r.OUT if parent=="round" else share.cold.DEST
        base=c.read(folder/"allocations.json")
        assert set(base)==set(totals[label]) and len(base)==37
        for key,ref in base.items():
            row=totals[label][key]
            assert [row["seen"],row["matched"]]==mm.admissions(key,scans)
            assert row["final"]==0 and 0<row["peak"]<=ref["peak"]
            assert row["matched"] or row["peak"]==ref["peak"]
            assert all(row[k]==ref[k] for k in ("output","count","requested","final"))
            cases.append(dict(case=key,parent=parent,candidate=label,seen=row["seen"],matched=row["matched"],
                count=row["count"],requested=row["requested"],before=ref["peak"],after=row["peak"],
                change_pct=round(100*(row["peak"]/ref["peak"]-1),6)))
        print(label,"lower peak in",sum(x["after"]<x["before"] for x in cases if x["candidate"]==label))
    m.write_csv(OUT/"traffic.csv",cases)
    test=c.read(OUT/"recovery.json")
    assert test["recipe"]==lab.sha(Path(p10_fault.__file__)) and test["hook"]==lab.sha(SRC/"fault.c")
    assert set(test["cases"])=={k+"/emit-llvm" for k in ("todo-pg","router/renamed","router/reordered")}
    for key,case in test["cases"].items():
        normal,inner,outer,panic=case["rows"]
        assert [x["forced"] for x in case["rows"]]==list(range(4))
        assert all(x["final"]==0 and 0<x["peak"]<=x["requested"] for x in case["rows"])
        assert [x["abi"] for x in case["rows"]]==[1,1,2,0]
        assert [x["driver"] for x in case["rows"]]==[1,1,1,0]
        assert [x["status"] for x in case["rows"]]==[0,0,0,119]
        assert normal["output"]==scans[key]["output"] and normal["output"]!=case["off"]
        assert inner["output"]==outer["output"]==case["off"] and panic["output"]==lab.digest(b"")
        assert normal["matched"]==totals["shared"][key]["matched"] and panic["matched"]==1
        for field in ("seen","matched"):
            assert inner[field]==outer[field]==2*normal[field]
    print("Verified 109 inputs per candidate and 12 recovery runs")



def pressure():
    trace=c.read(OUT/"curve.json")
    assert trace["counter"]==lab.sha(SRC/"curve.c") and trace["probe"]==lab.sha(b.alloc.PROBE)
    assert trace["recipe"]==lab.sha(Path(p10_curve.__file__))
    old=c.read(share.cold.DEST/"allocations.json")[bench.FULL]
    new=c.read(OUT/"allocations.json")["both"][bench.FULL]
    assert trace["output"]==old["output"]==new["output"]
    samples=trace["samples"]
    assert samples["P10"]==[new["seen"],new["matched"]]
    compared,smaller,first,last=samples["compared"]
    assert compared==old["count"]==new["count"] and 0<first<=last<=compared
    assert 0<smaller<=last-first+1
    assert samples["baseline"][1]==old["peak"] and samples["candidate"][2]==new["peak"]
    gap=samples["gap"][1]-samples["gap"][2]
    for name in ("baseline","candidate","gap"):
        index,before,after=samples[name]
        assert 0<index<=compared and 0<after<=before<=old["peak"] and after<=new["peak"]
        assert before-after<=gap
    assert smaller==last-first+1 and samples["candidate"][0]<first
    trace=c.read(OUT/"peak.json")
    assert trace["counter"]==lab.sha(p.SRC/"peak.c") and trace["sites"]==lab.sha(SITES)
    assert trace["guard"]==lab.sha(SRC/"share.c")
    assert trace["input"]==dict(ir=c.read(OUT/"build.json")["variants"]["cold"]["ir"])
    index=p.sites()
    snapshot,parts=p9_peaks.parse(trace["lines"],new,index)
    assert snapshot["request"]==samples["candidate"][0]
    stack=[index[int(i)] for i in snapshot["stack"].split()]
    m.write_csv(OUT/"peak-stack.csv",stack)
    owners=[]
    for row in sorted(parts["O"],key=lambda x:-x[2]):
        site=index[row[0]]
        owners.append(dict(**dict(zip(p9_peaks.COLUMNS,row)),file=site["file"],
                           line=site["line"],expression=site["expression"]))
    m.write_csv(OUT/"peak-owners.csv",owners)
    print("Compared",compared,"request sizes. Largest simultaneous saving",gap,"bytes.")


def timings():
    plan=c.read(OUT/"plan.json")
    assert plan==mm.spec() and plan["rounds"]==10
    rows=[]
    for key,digest in plan["tasks"].items():
        records=c.read(OUT/"pairs"/(key.replace("/","-")+".json"))
        assert len(records)==11
        for obs,order in zip(records,[plan["warmup"],*plan["orders"]]):
            assert obs["output"]==digest and obs["order"]==order and set(obs["metrics"])==set(mm.ARMS)
            assert all(len(x)==4 and min(x)>=0 and min(x[:2])>0 for x in obs["metrics"].values())
        for base,candidate in (*mm.COMPARISONS,("round","both")):
            assert sum(x.index(base)<x.index(candidate) for x in plan["orders"])==5
            row=dict(case=key,baseline=base,candidate=candidate)
            for column,name,unit in [(1,"MiB",2**20),(0,"ms",1e6)]:
                series=[]
                for arm,tag in [(base,"base"),(candidate,"candidate")]:
                    values=[sample["metrics"][arm][column]/unit for sample in records[1:]]
                    q1,mid,q3=quantiles(values,n=4,method="inclusive")
                    for ending,v in [("",mid),("_q1",q1),("_q3",q3)]:
                        row[name+"_"+tag+ending]=round(v,6)
                    series.append(values)
                center,low,high=interval(series[1],series[0])
                ratios=[b/a for a,b in zip(*series)]
                sensitivity=[median(x) for x in combinations(ratios,8)]
                for field,v in [("ratio",center),("low",low),("high",high),
                                ("omit_two_min",min(sensitivity)),("omit_two_max",max(sensitivity))]:
                    row[name+"_"+field]=round(v,7)
                row[name+"_lower_pairs"]=sum(x<1 for x in ratios)
                row[name+"_result"]="improved" if high<1 else "regressed" if low>1 else "inconclusive"
            rows.append(row)
            if key==bench.FULL:
                print(base,candidate,*(row[k] for k in ("MiB_ratio","MiB_result","ms_ratio","ms_result")))
    m.write_csv(OUT/"summary.csv",rows)


if __name__=="__main__":
    checks(scan())
    pressure()
    timings()
