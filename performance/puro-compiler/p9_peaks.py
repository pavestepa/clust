"""Reconcile first-peak snapshots with independent unprofiled-site counters."""
import argparse
from collections import defaultdict
import lab
import p9_profile as p
from p9_profile import OUT, ROOT, SRC, bench, c, m, r

COLUMNS = "site blocks bytes largest escaped small earlier end_same_phase immediately_retired".split()


def parse(lines, ref, index):
    parts=defaultdict(list)
    for line in lines:
        tag,*values=line.split()
        assert tag in ("K","T","O","L","D","B","P")
        nums=list(map(int,values))
        assert min(nums)>=0
        parts[tag].append(nums)
    (request,blocks,phase,site,*stack),=parts["K"]
    (count,total,peak,final,high,captured),=parts["T"]
    assert [count,total,peak,final]==[ref[k] for k in ("count","requested","peak","final")]
    assert peak==captured and final==0 and 0<blocks<=high and 0<request<=count
    assert phase in stack and site in index and all(x in index for x in stack)
    assert index[phase]["file"]=="driver.cl"
    snap=dict(request=request,blocks=blocks,peak=peak,high_blocks=high,phase=phase,site=site,
              stack=" ".join(map(str,stack)))
    for tag in "OLD":
        rows=parts[tag]
        assert len({x[0] for x in rows})==len(rows)
        for key,n,size,biggest,*fields in rows:
            assert key in index and 0<n<=blocks and 0<biggest<=size and len(fields)==5
            assert all(x<=size for x in fields)
        assert sum(x[1] for x in rows)==blocks and sum(x[2] for x in rows)==peak
        for pos in range(4,len(COLUMNS)):
            value=sum(x[pos] for x in rows)
            assert snap.setdefault(COLUMNS[pos],value)==value
    for key,seq,start,stop,entry,maximum,exit_live in parts["P"]:
        assert index[key]["file"]=="driver.cl" and seq>0 and start<stop<=count
        assert entry<=maximum<=peak and exit_live<=peak
    assert any(k==phase and start<request<=stop and maximum==peak
               for k,_,start,stop,_,maximum,_ in parts["P"])
    for key,born,local,size in parts["B"]:
        assert index[key]["file"]=="driver.cl" and local<=born<=count and size<=total
    assert sum(x[1] for x in parts["B"])<=count
    return snap,parts


def summarize(arm):
    index=p.sites()
    data=c.read(OUT/(arm+"-snapshots.json"))
    folder=r.OUT if arm=="round" else OUT
    refs=c.read(folder/"allocations.json")
    assert set(data["cases"])==set(refs) and data["sites"]==lab.sha(p.SITES)
    assert data["counter"]==lab.sha(SRC/"peak.c")
    expected=(c.read(r.OUT/"plan.json")["build"] if arm=="round" else
              {"ir":c.read(OUT/"build.json")["ir"]})
    assert data["input"]==expected
    peaks=[]
    phases=[]
    top=[]
    for key,lines in data["cases"].items():
        snap,parts=parse(lines,refs[key],index)
        peaks.append(dict(case=key,driver_expression=index[snap["phase"]]["expression"],**snap))
        if key!=bench.FULL:
            continue
        for tag in "OLD":
            for row in sorted(parts[tag],key=lambda x:-x[2]):
                site=index[row[0]]
                top.append(dict(group=tag,**dict(zip(COLUMNS,row)),file=site["file"],
                                line=site["line"],expression=site["expression"]))
        origins={i:(n,size) for i,n,size,*_ in parts["D"]}
        births={i:(n,local,size) for i,n,local,size in parts["B"]}
        # Birth and snapshot totals are per site, so do not join repeated invocations.
        assert len({x[0] for x in parts["P"]})==len(parts["P"])
        for i,_,start,stop,entry,maximum,end in parts["P"]:
            n,size=origins.get(i,(0,0))
            born,local,freed=births.get(i,(0,0,0))
            assert n<=born
            phases.append(dict(site=i,line=index[i]["line"],expression=index[i]["expression"],
                entry=entry,peak_here=maximum,exit=end,at_peak=size,blocks_at_peak=n,
                born=born,local=local,local_final_bytes=freed,first_request=start+1,last_request=stop))
        print(arm,key,snap,flush=True)
    by_file={}
    for row in top:
        if row["group"]!="O":
            continue
        totals=by_file.setdefault(row["file"],dict(file=row["file"],blocks=0,bytes=0,
                                  earlier=0,started_here=0,end_same_phase=0,small=0))
        for name in ("blocks","bytes","earlier","end_same_phase","small"):
            totals[name]+=row[name]
        totals["started_here"]+=row["bytes"]-row["earlier"]
    files=sorted(by_file.values(),key=lambda x:-x["bytes"])
    assert sum(row["bytes"] for row in files)==refs[bench.FULL]["peak"]
    for name,rows in [("peaks",peaks),("phases",phases),("owners",top),("origins",files)]:
        m.write_csv(OUT/(arm+"-"+name+".csv"),rows)


def collect(arm):
    ref=p.freeze()
    root,ir,folder=ROOT,p.IR,r.OUT
    if arm=="regions":
        root,ir,folder=ROOT/"detail",ROOT/"regions.ll",OUT
        ref=dict(ir=c.read(OUT/"build.json")["ir"])
    p.instrument(root,ir,ref)
    info=p.link(root,ref)
    base=c.read(folder/"allocations.json")
    cases={}
    for key,path in bench.paths().items():
        cases[key]=p.trace(root,key,path,base[key]).read_text().splitlines()
    assert p.freeze()
    c.save(OUT/(arm+"-snapshots.json"),dict(**info,cases=cases))
    summarize(arm)


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("arm",choices=("round","regions"))
    parser.add_argument("--offline",action="store_true")
    args=parser.parse_args()
    if args.offline:
        summarize(args.arm)
    else:
        with c.lock():
            collect(args.arm)
