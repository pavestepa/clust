"""P8 pilot. Recycle a freed vector copy at the same cyclic call site, exact size only."""
import os
from pathlib import Path
import subprocess

import c9_measure as c
import lab
import p7_measure as m
import p7_profile as p
import p7_summary

LIMIT = 32768
PROBE = lab.HERE/"p8_reuse.c"
OUT = Path(os.environ.get("PURO_P8_DIR",m.OUT/"reuse"))


def eligible(sites):
    # Select from control flow and callee identity alone, without using profiles.
    return sorted(i for i,s in sites.items() if int(s["in_cycle"]) and s["callee"].startswith("$core_vec.copy$"))


def build(limit, sites, selected):
    header = "static const unsigned char selected[SITES+1] = {\n"
    header += "".join(f"    [{i}]=1,\n" for i in selected)
    (p.ROOT/"p8_selection.h").write_text(header+"};\n")
    obj = p.ROOT/"reuse.o"
    exe = p.ROOT/("reuse-"+str(limit))
    subprocess.run(["clang","-std=c11","-O2","-Wall","-Wextra","-Werror",f"-DSITES={len(sites)}",
                    f"-DLIMIT={limit}","-I",p.ROOT,PROBE,"-c","-o",obj],check=True)
    subprocess.run(["clang","-O2",c.BOOT/"io.c",obj,p.ROOT/"profile.o","-o",exe],check=True)
    return exe


def trial(exe, limit, selected, key, path, total, full):
    digest, log = m.execute(exe,path,key.split("/")[-1],full)
    count,requested,peak,final,hits,reused,held,resident = map(int,log[0].split())
    assert dict(count=count,requested=requested,peak=peak,final=final,output=digest)==total
    assert 0<=hits<=count and 0<=reused<=requested and 0<=held<=limit
    assert peak<=resident<=peak+held and (limit or not hits)
    breakdown = {}
    for line in log[1:]:
        site, n, size = map(int,line.split())
        assert site in selected and site not in breakdown
        breakdown[site] = [n,size]
    assert sum(a for a,b in breakdown.values())==hits and sum(b for a,b in breakdown.values())==reused
    return dict(case=key, budget=limit, logical_count=count, requests=count-hits, hits=hits,
                logical_bytes=requested, requested_bytes=requested-reused, reused_bytes=reused,
                peak_live=peak, peak_with_spares=resident, max_held=held, final=final,
                output=digest),breakdown


def run():
    boot = p.p7_map.freeze()
    sites, _ = p7_summary.read_trace(m.OUT)
    assert {k:{f:str(v) for f,v in item.items()} for k,item in p.p7_sites.resolve().items()}==sites
    selected = eligible(sites)
    assert selected
    totals = c.read(m.OUT/"totals.json")
    exes = {limit:build(limit,sites,selected) for limit in (0,LIMIT)}
    tasks = [(key,path,False) for key,path,_ in m.pinned()]
    tasks.append(("compiler/full/emit-llvm",c.BOOT/"clust/driver.cl",True))
    plan = dict(control=lab.sha(m.OUT/"plan.json"), totals=lab.sha(m.OUT/"totals.json"),
                sites=selected, probe=lab.sha(PROBE), cases=[k for k,_,_ in tasks],
                binaries={str(k):lab.sha(v) for k,v in exes.items()})
    c.save(OUT/"plan.json",plan)
    results, details = [], {}
    for key,path,full in tasks:
        for limit,exe in exes.items():
            row, breakdown = trial(exe,limit,selected,key,path,totals[key],full)
            if limit:
                details[key] = breakdown
                print(key,row["hits"],row["reused_bytes"],row["max_held"],flush=True)
            results.append(row)
    assert p.p7_map.freeze()==boot
    m.write_csv(OUT/"results.csv",results)
    c.save(OUT/"sites.json",details)


if __name__=="__main__":
    with c.lock():
        run()
