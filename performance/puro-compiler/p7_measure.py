"""P7 allocation attribution. Untimed, no changes to compiler or runtime sources."""
import csv
import os
from pathlib import Path
import subprocess
import tempfile

import lab
import c9_measure as c
import c9_allocations
import c9_cases
import p7_map
import p7_profile as p

BASE = lab.ROOT/"performance/results/2026-12-17/puro-compiler"
OUT = Path(os.environ.get("PURO_P7_DIR", BASE/"p7"))
FIELDS = "site calls inclusive_count inclusive_bytes fresh fresh_bytes resizes resize_bytes largest peak local repeats repeat_bytes released_bytes".split()


def pinned():
    # Only use the C9 input hashes. Allow an identical C8 tree in a fresh directory.
    plans = {x["name"]:x for x in c9_cases.cases() if x["command"]=="check"}
    focus = {x["name"]:x for x in c.cases("focus") if x["command"]=="check"}
    ref = c.read(BASE/"allocations.json")["observations"][c.ON]["cases"]
    for suite, paths in (("focus",focus), ("scale",plans)):
        for t in c.read(BASE/suite/"plan.json")["tasks"]:
            key = t["name"]+"/"+t["command"]
            if key not in ref:
                continue
            current = paths[t["name"]]
            assert current["source"]==t["source"] and current.get("files")==t.get("files")
            c.verify_source(current)
            yield key, Path(current["path"]), ref[key]


def execute(binary, path, command, full=False):
    env = c.env("optimize")
    env["PATH"] = str(c.BOOT/"no-external-tools")
    args = [binary,command,path,"--release","--overflow-checks=on"]
    with tempfile.TemporaryDirectory(dir=p.ROOT) as folder:
        ir = Path(folder)/"output"
        with ir.open("wb") as stream:
            proc = subprocess.run(args,cwd=c.BOOT if full else lab.REFERENCE,env=env,stdout=stream,
                                  stderr=subprocess.PIPE,timeout=900,check=True)
        return c.digest(ir),proc.stderr.splitlines()


def validate(rows, total, sites):
    assert set(total)=={"count","requested","peak","final","output"}
    assert total["final"]==0 and 0<total["peak"]<=total["requested"]
    assert len({r["site"] for r in rows})==len(rows)
    for r in rows:
        assert r["site"] in sites and min(r.values())>=0
        assert r["fresh"]+r["resizes"]<=r["inclusive_count"]
        assert r["fresh_bytes"]+r["resize_bytes"]<=r["inclusive_bytes"]
        assert r["repeats"]<=r["local"]<=r["fresh"]
        assert r["repeat_bytes"]<=r["fresh_bytes"]
        assert r["largest"]<=r["peak"]<=total["peak"]
    assert sum(r["fresh"]+r["resizes"] for r in rows)==total["count"]
    assert sum(r["fresh_bytes"]+r["resize_bytes"] for r in rows)==total["requested"]


def profile(key, path, expected, sites, full=False):
    command = key.split("/")[-1]
    digest, log = execute(p.DRIVER,path,command,full)
    count,size,peak,final = map(int,log[0].split())
    total = dict(count=count,requested=size,peak=peak,final=final,output=digest)
    assert total==expected, (key,total,expected)
    rows = []
    for line in log[1:]:
        numbers = list(map(int,line.split()))
        assert len(numbers)==len(FIELDS)
        rows.append(dict(zip(FIELDS,numbers)))
    validate(rows,total,sites)
    print(key,count,size,"bytes",len(rows),"sites including callers", flush=True)
    return rows


def write_csv(path, rows):
    with path.open("w",newline="") as out:
        writer = csv.DictWriter(out,fieldnames=rows[0].keys(),lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)


def main():
    boot = p7_map.freeze()
    sites = p.link()
    tasks = list(pinned())
    assert len(tasks)==36
    entry = c.BOOT/"clust/driver.cl"
    receipt = dict(c8=lab.sha(c.BOOT/"build.json"), source_map=c.read(p.ROOT/"mapping.json"),
                   profile=lab.sha(p.DRIVER),counter=lab.sha(p.PROBE),host=boot["stages"][c.ON]["binary"],
                   c9=lab.sha(BASE/"allocations.json"), inputs={key:lab.sha(path) for key,path,_ in tasks},
                   flags=boot["flags"], mode="optimize", full_ir=boot["stages"][c.ON]["ir"])
    receipt["inputs"]["compiler/full/emit-llvm"] = lab.sha(entry)
    c.save(OUT/"plan.json",receipt)
    raw, totals = [], {}
    for key,path,expected in tasks:
        rows = profile(key,path,expected,sites)
        totals[key] = expected
        raw.extend(dict(case=key,**r) for r in rows)
    # The full port had no C9 allocation baseline. Cross-check with the separate
    # aggregate C9 probe on the identical verified IR before trusting attribution.
    key = "compiler/full/emit-llvm"
    print("full compiler control",flush=True)
    driver = c9_allocations.OUT/c.ON
    control = c.read(BASE/"allocations.json")["observations"][c.ON]
    if not driver.exists() or lab.sha(driver)!=control["binary"]:
        c9_allocations.OUT = p.ROOT/"baseline"
        c9_allocations.OUT.mkdir(exist_ok=True,parents=True)
        driver = c9_allocations.build_clust(c.ON)
    assert lab.sha(c9_allocations.PROBE)==c.read(BASE/"allocations.json")["probe"]
    digest,log = execute(driver,entry,"emit-llvm",True)
    assert digest==receipt["full_ir"] and len(log)==1
    count,size,peak,final = map(int,log[0].split())
    totals[key] = dict(count=count,requested=size,peak=peak,final=final,output=digest)
    rows = profile(key,entry,totals[key],sites,True)
    raw.extend(dict(case=key,**r) for r in rows)
    assert p7_map.freeze()==boot
    write_csv(OUT/"sites.csv",[sites[i] for i in sorted(sites)])
    write_csv(OUT/"counters.csv",raw)
    c.save(OUT/"totals.json",totals)


if __name__=="__main__":
    with c.lock():
        main()
