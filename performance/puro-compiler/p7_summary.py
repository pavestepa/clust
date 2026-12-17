"""Reproduce the P7 site rankings and verify saved counts without running compilers."""
from collections import defaultdict
import csv

import c9_measure as c
import lab
import p7_measure as m
import p7_map


def read_trace(folder):
    with (folder/"sites.csv").open(newline="") as src:
        sites = {int(row["site"]):row for row in csv.DictReader(src)}
    groups = defaultdict(list)
    with (folder/"counters.csv").open(newline="") as src:
        for record in csv.DictReader(src):
            key = record.pop("case")
            assert set(record)==set(m.FIELDS)
            groups[key].append({k:int(v) for k,v in record.items()})
    return sites, groups


def summarize(folder=m.OUT):
    plan = c.read(folder/"plan.json")
    assert plan["counter"]==lab.sha(m.p.PROBE)
    assert plan["source_map"]["exporter"]==lab.sha(p7_map.TRACE)
    assert plan["c9"]==lab.sha(m.BASE/"allocations.json")
    c8 = c.read(lab.HERE/"checkpoints/c8/build.json")
    assert plan["host"]==c8["stages"][c.ON]["binary"]
    assert plan["full_ir"]==c8["stages"][c.ON]["ir"]==plan["source_map"]["ir"]
    sites, groups = read_trace(folder)
    totals = c.read(folder/"totals.json")
    expected = c.read(m.BASE/"allocations.json")["observations"][c.ON]["cases"]
    assert set(totals)==set(expected)|{"compiler/full/emit-llvm"}==set(groups)==set(plan["inputs"])
    assert totals["compiler/full/emit-llvm"]["output"]==plan["full_ir"]
    assert all(totals[name]==record for name,record in expected.items())
    summary, hot = [], []
    for key,rows in groups.items():
        total = totals[key]
        m.validate(rows,total,sites)
        charged = [row for row in rows if row["fresh"]+row["resizes"]]
        for field in ("fresh","fresh_bytes","resizes","resize_bytes","repeats","repeat_bytes"):
            total[field] = sum(row[field] for row in charged)
        volumes = {r["site"]:r["fresh_bytes"]+r["resize_bytes"] for r in charged}
        in_cycle = sum(size for site,size in volumes.items() if sites[site]["in_cycle"]=="1")
        summary.append(dict(case=key,active_sites=len(charged),cycle_bytes=in_cycle,
                            **{k:v for k,v in total.items() if k!="output"}))
        for rank,r in enumerate(sorted(charged,key=lambda r:-volumes[r["site"]])[:20],1):
            site = sites[r["site"]]
            size = volumes[r["site"]]
            hot.append(dict(case=key,rank=rank,requested=size,percent=round(100*size/total["requested"],4),
                            **{k:site[k] for k in ("file","line","name","block","in_cycle","expression")},**r))
    m.write_csv(folder/"summary.csv",summary)
    m.write_csv(folder/"hotspots.csv",hot)
    print("Validated",len(sites),"static sites and",len(groups),"profiles")
    for item in summary:
        if item["case"] in ("todo-pg/check","compiler/full/emit-llvm"):
            print(item)


if __name__=="__main__":
    summarize()
