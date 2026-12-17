"""Follow-up to P8. Isolate physical request size from observable vector length and capacity."""
from concurrent.futures import ThreadPoolExecutor
from itertools import permutations
import subprocess
import tempfile
from pathlib import Path
from statistics import median, mean

import lab
import c9_measure as c
from c9_summary import interval
import p7_measure as m
import p8_build as b
import p8_measure as bench

OUT=b.OUT/"round"
LABEL="round"
ARMS=("base","both",LABEL)
ORDERS=[list(x) for x in permutations(ARMS)]*2
CASES=bench.TASKS[:-1]

# The host has already guarded 5 <= bound <= 4096. Change only the
# requested byte count. Both arms still store the exact logical capacity.
OLD=b"  %p8.amount = shl i64 %p8.bound, 3"
DECL=b"declare i64 @llvm.ctlz.i64(i64, i1 immarg)\n"
ROUND=b"""  %p8.prev = sub i64 %p8.bound, 1
  %p8.zeros = call i64 @llvm.ctlz.i64(i64 %p8.prev, i1 false)
  %p8.bits = sub i64 64, %p8.zeros
  %p8.amount = shl i64 8, %p8.bits"""


def verify_bytes():
    # Test the actual LLVM instructions at every admitted size.
    with tempfile.TemporaryDirectory(dir=b.ROOT) as folder:
        root=Path(folder)
        ir=DECL+b"define i64 @amount(i64 %p8.bound) {\n"+ROUND+b"\n  ret i64 %p8.amount\n}\n"
        (root/"size.ll").write_bytes(ir)
        (root/"check.c").write_text("""
#include <assert.h>
#include <stdint.h>
extern uint64_t amount(uint64_t);
int main(void) {
    for (uint64_t n = 5; n <= 4096; ++n) {
        uint64_t cap = 4;
        while (cap < n) cap *= 2;
        assert(amount(n) == cap * 8);
    }
}
""")
        subprocess.run(["clang","-O3","-Wno-override-module","size.ll","check.c","-o","check"],
                       cwd=root,check=True)
        subprocess.run([root/"check"],check=True)


def build():
    source=(b.IR/"both.ll").read_bytes()
    assert lab.digest(source)==c.read(b.OUT/"build.json")["variants"]["both"]["ir"]
    assert source.count(OLD)==1 and b"@llvm.ctlz.i64" not in source
    assert b"%p8.useful = icmp ult i64 %p8.offset, 4092" in source
    changed=DECL+source.replace(OLD,ROUND)
    assert changed[len(DECL):].replace(ROUND,OLD)==source
    (b.IR/"round.ll").write_bytes(changed)
    del source,changed
    (b.ROOT/LABEL).mkdir(exist_ok=True)
    with ThreadPoolExecutor(max_workers=2) as pool:
        probe=pool.submit(b.probe,LABEL)
        info=b.assemble(LABEL)
        info["probe"]=probe.result()
    return info


def profile(roots):
    rows={}
    ref=c.read(b.OUT/"allocations.json")["both"]
    for key,path in roots.items():
        _,obs,_,err=bench.observe(key,path,LABEL,True)
        count,total,peak,final=map(int,err.split())
        assert obs[:2]==[0,ref[key]["output"]] and count==ref[key]["count"]
        assert final==0 and 0<peak<=total and total>=ref[key]["requested"]
        rows[key]=dict(count=count,requested=total,peak=peak,final=final,output=obs[1])
    c.save(OUT/"allocations.json",rows)
    print("Round allocation control",rows[bench.FULL],flush=True)


def main():
    bench.verify_build()
    verify_bytes()
    roots=bench.paths()
    control=c.read(b.OUT/"plan.json")
    assert control==bench.suite()
    dest=OUT/"plan.json"
    if not dest.exists():
        info=build()
        c.save(dest,dict(parent=lab.sha(b.OUT/"plan.json"),build=info,arms=list(ARMS),cases=list(CASES),
                         primary="rss_bytes",secondary=["elapsed_ns","requested","peak"],
                         orders=ORDERS,warmup=list(ARMS),checked_bounds=[5,4096]))
    plan=c.read(dest)
    assert plan["parent"]==lab.sha(b.OUT/"plan.json") and plan["orders"]==ORDERS
    assert plan["build"]["binary"]==lab.sha(b.binary(LABEL))
    assert plan["build"]["probe"]==lab.sha(b.ROOT/LABEL/"probe")
    if not (OUT/"allocations.json").exists():
        profile(roots)
    records={}
    for key in CASES:
        rows=[]
        for sequence in [list(ARMS),*ORDERS]:
            values={}
            for mode in sequence:
                metrics=[]
                for _ in range(control["tasks"][key]["batch"]):
                    sample,result=bench.observe(key,roots[key],mode)
                    assert result==[0,control["tasks"][key]["output"],lab.digest(b"")]
                    metrics.append(sample)
                values[mode]=metrics
            rows.append(dict(order=sequence,metrics=values,output=control["tasks"][key]["output"]))
        records[key]=rows
        c.save(OUT/"samples.json",records)
        print("Completed",key,flush=True)
    bench.verify_build()
    verify()


def verify():
    spec=c.read(OUT/"plan.json")
    assert spec["parent"]==lab.sha(b.OUT/"plan.json") and spec["orders"]==ORDERS
    assert spec["checked_bounds"]==[5,4096] and spec["cases"]==list(CASES)
    tasks=c.read(b.OUT/"plan.json")["tasks"]
    data=c.read(OUT/"allocations.json")
    exact=c.read(b.OUT/"allocations.json")["both"]
    assert set(data)==set(exact)
    for k,r in data.items():
        assert r["count"]==exact[k]["count"] and r["output"]==exact[k]["output"]
        assert r["requested"]>=exact[k]["requested"] and 0<r["peak"]<=r["requested"] and r["final"]==0
    inputs=c.read(OUT/"samples.json")
    assert set(inputs)==set(CASES)
    totals=[]
    for key in CASES:
        samples=inputs[key]
        assert [x["order"] for x in samples]==[list(ARMS),*ORDERS]
        for x in samples:
            assert set(x["metrics"])==set(ARMS) and x["output"]==tasks[key]["output"]
            for vals in x["metrics"].values():
                assert len(vals)==tasks[key]["batch"] and all(len(v)==4 and min(v[:2])>0 for v in vals)
        for ref in ARMS[:2]:
            result=dict(case=key,candidate=LABEL,baseline=ref)
            for i,metric,unit in [(1,"MiB",2**20),(0,"ms",1e6)]:
                series=[]
                for mode in (LABEL,ref):
                    vals=[mean(v[i] for v in x["metrics"][mode])/unit for x in samples[1:]]
                    result[metric+("_candidate" if mode==LABEL else "_baseline")]=round(median(vals),6)
                    series.append(vals)
                center,lo,hi=interval(*series)
                for label,n in (("ratio",center),("lower",lo),("upper",hi)):
                    result[metric+"_"+label]=round(n,7)
                result[metric+"_result"]="improved" if hi<1 else "regressed" if lo>1 else "inconclusive"
            totals.append(result)
            if ref=="base":
                print(key,*(result[field] for field in ("MiB_ratio","MiB_result","ms_ratio","ms_result")))
    m.write_csv(OUT/"summary.csv",totals)


if __name__=="__main__":
    with c.lock(wait=True):
        main()
