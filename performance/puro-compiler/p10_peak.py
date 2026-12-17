"""Locate the new high-water mark with a separate P9 call-site probe."""
import lab
import p9_peaks
import p9_profile as p
from p10_build import OUT, ROOT, SRC, SITES, bench, c, link


def locate():
    root=ROOT/"detail"
    module=ROOT/"cold/driver.ll"
    ref=dict(ir=c.read(OUT/"build.json")["variants"]["cold"]["ir"])
    p.instrument(root,module,ref)
    info=c.read(root/"instrument.json")
    assert info["input"]==ref and info["sites"]==lab.sha(SITES)
    assert info["object"]==lab.sha(root/"profile.o") and info["header"]==lab.sha(root/"sites.h")
    entries=[i for i,row in p.sites().items() if row["file"]=="driver.cl"]
    (root/"phases.h").write_text("static const unsigned char driver[SITES+1] = {\n"
        +"".join(f"    [{i}]=1,\n" for i in entries)+"};\n")
    link(root/"profile.o",root/"profile","-I",root,p.SRC/"peak.c",SRC/"share.c")
    totals=c.read(OUT/"allocations.json")["both"][bench.FULL]
    log=p.trace(root,bench.FULL,bench.paths()[bench.FULL],totals)
    lines=log.read_text().splitlines()
    snap,_=p9_peaks.parse(lines,totals,p.sites())
    assert snap["request"]==c.read(OUT/"curve.json")["samples"]["candidate"][0]
    c.save(OUT/"peak.json",dict(**info,profile=lab.sha(root/"profile"),counter=lab.sha(p.SRC/"peak.c"),
                                guard=lab.sha(SRC/"share.c"),lines=lines))
    print(snap,flush=True)


if __name__=="__main__":
    with c.lock():
        locate()
