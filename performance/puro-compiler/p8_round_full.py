"""Independently pair the rounded reservation with C8 on the compiler project."""
from statistics import median, quantiles

import c9_measure as c
from c9_summary import interval
import lab
import p8_build as b
import p8_measure as bench
import p8_round as r

ARMS=["base",r.LABEL]
ORDERS=[ARMS,ARMS[::-1]]*5
PLAN=r.OUT/"full-plan.json"
DATA=r.OUT/"full-pairs.json"


def spec():
    return dict(case=bench.FULL,warmup=ARMS,orders=ORDERS,parent=lab.sha(r.OUT/"plan.json"),
                primary="rss_bytes",secondary=["elapsed_ns"],flags=b.FLAGS,target="optimize",
                output=c.read(b.OUT/"build.json")["variants"]["base"]["ir"])


def verify():
    plan=spec()
    assert c.read(PLAN)==plan
    rows=c.read(DATA)
    assert [row["order"] for row in rows]==[ARMS,*ORDERS]
    for row in rows:
        assert row["output"]==plan["output"] and set(row["metrics"])==set(ARMS)
        assert all(len(s)==4 and min(s[0:2])>0 for s in row["metrics"].values())
    result=dict(case=bench.FULL,candidate=r.LABEL,baseline="base",rounds=len(ORDERS))
    for pos,key,unit in [(1,"MiB",2**20),(0,"ms",1e6)]:
        series=[]
        for name,mode in zip(["baseline","candidate"],ARMS):
            values=[row["metrics"][mode][pos]/unit for row in rows[1:]]
            q1,mid,q3=quantiles(values,n=4,method="inclusive")
            assert mid==median(values)
            for label,x in (("",mid),("_q1",q1),("_q3",q3)):
                result[key+"_"+name+label]=round(x,6)
            series.append(values)
        center,lo,hi=interval(series[1],series[0])
        for label,x in (("ratio",center),("lower",lo),("upper",hi)):
            result[key+"_"+label]=round(x,7)
        result[key+"_result"]="improved" if hi<1 else "regressed" if lo>1 else "inconclusive"
    c.save(r.OUT/"full-summary.json",result)
    print(result)


def main():
    bench.verify_build()
    info=c.read(r.OUT/"plan.json")
    assert info["parent"]==lab.sha(b.OUT/"plan.json")
    assert info["build"]["binary"]==lab.sha(b.binary(r.LABEL))
    plan=spec()
    if PLAN.exists():
        assert c.read(PLAN)==plan
    else:
        c.save(PLAN,plan)
    rows=c.read(DATA) if DATA.exists() else []
    for i,sequence in enumerate([ARMS,*ORDERS]):
        if i<len(rows):
            assert rows[i]["order"]==sequence
            continue
        metrics={}
        for arm in sequence:
            sample,obs=bench.observe(bench.FULL,b.SOURCE,arm)
            assert obs==[0,plan["output"],lab.digest(b"")]
            metrics[arm]=sample
        rows.append(dict(metrics=metrics,output=plan["output"],order=sequence))
        c.save(DATA,rows)
        print(i,*(f"{mode} {m[0]/1e9:.3f}s {m[1]/2**20:.1f}MiB" for mode,m in metrics.items()),flush=True)
    bench.verify_build()
    assert info["build"]["binary"]==lab.sha(b.binary(r.LABEL))
    verify()


if __name__=="__main__":
    with c.lock(wait=True):
        main()
