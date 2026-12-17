"""Check the rounded executable on C7 and repeat the short syntax control."""
from itertools import permutations
from statistics import median, mean

import lab
import c6_compare
import c9_measure as c
from c9_summary import interval
import p8_build as b
import p8_measure as bench
import p8_round as r

KEY="todo-pg/syntax"
FOLDER=r.OUT/"syntax"
BATCH=10
ORDERS=[list(x) for x in permutations(r.ARMS)]*6


def verify():
    spec=c.read(FOLDER/"plan.json")
    assert spec["case"]==KEY and spec["orders"]==ORDERS and spec["batch"]==BATCH
    assert spec["parent"]==lab.sha(r.OUT/"plan.json")
    assert spec["expected"]==c.read(b.OUT/"plan.json")["tasks"][KEY]["output"]
    assert c.read(r.OUT/"corpus.json")==c.read(b.OUT/"checks.json")["corpus"]["expected"]
    rows=c.read(FOLDER/"samples.json")
    assert [row["order"] for row in rows]==[list(r.ARMS),*ORDERS]
    for row in rows:
        assert set(row["metrics"])==set(r.ARMS) and row["output"]==spec["expected"]
        for batch in row["metrics"].values():
            assert len(batch)==BATCH and all(len(v)==4 and min(v[:2])>0 for v in batch)
    summary={}
    for i,metric,unit in [(0,"ms",1e6),(1,"MiB",2**20)]:
        series={mode:[mean(x[i] for x in row["metrics"][mode])/unit for row in rows[1:]]
                for mode in r.ARMS}
        summary[metric]=dict(medians={k:median(v) for k,v in series.items()},
                round_vs_base=interval(series["round"],series["base"]),
                round_vs_exact=interval(series["round"],series["both"]))
    c.save(FOLDER/"summary.json",summary)
    print(summary)


def main():
    bench.verify_build()
    info=c.read(r.OUT/"plan.json")
    assert info["parent"]==lab.sha(b.OUT/"plan.json")
    assert info["build"]["binary"]==lab.sha(b.binary("round"))
    old=c.read(b.OUT/"checks.json")["corpus"]["expected"]
    fresh={}
    for name,path,_ in c6_compare.sources():
        _,obs=bench.observe("corpus/emit-llvm",path,"round")
        assert obs==old[name],name
        fresh[name]=obs
    c.save(r.OUT/"corpus.json",fresh)
    path=bench.paths()[KEY]
    digest=c.read(b.OUT/"plan.json")["tasks"][KEY]["output"]
    c.save(FOLDER/"plan.json",dict(case=KEY,expected=digest,orders=ORDERS,batch=BATCH,
        primary="elapsed_ns",parent=lab.sha(r.OUT/"plan.json")))
    rows=[]
    for sequence in [list(r.ARMS),*ORDERS]:
        metrics={}
        for arm in sequence:
            batch=[]
            for _ in range(BATCH):
                sample,obs=bench.observe(KEY,path,arm)
                assert obs==[0,digest,lab.digest(b"")]
                batch.append(sample)
            metrics[arm]=batch
        rows.append(dict(metrics=metrics,order=sequence,output=digest))
    c.save(FOLDER/"samples.json",rows)
    verify()


if __name__=="__main__":
    with c.lock(wait=True):
        main()
