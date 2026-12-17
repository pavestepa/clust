"""Independent request-by-request check for the P9 and P9 + P10 compiler runs."""
import tempfile
from pathlib import Path
import lab
import p10_share as share
from p10_build import OUT, ROOT, SRC, b, bench, c, link


def compare(tmp):
    old=c.read(share.cold.DEST/"allocations.json")[bench.FULL]
    new=c.read(OUT/"allocations.json")["both"][bench.FULL]
    probe=b.alloc.PROBE.read_text()
    marker="    if (peak < live) peak = live;"
    assert probe.count(marker)==1 and old["output"]==new["output"]
    source=tmp/"probe.c"
    source.write_text('#include "curve.c"\n'+probe.replace(marker,marker+"\n    record(previous,n,live);"))
    trace=tmp/"reference.bin"
    result={}
    objects={}
    for mode,ref,obj in (("cold",old,share.cold.PROBE.with_suffix(".o")),
                         ("both",new,ROOT/"cold/probe.o")):
        objects[mode]=lab.sha(obj)
        exe=tmp/mode
        extra=[SRC/"share.c","-DP10_AUDIT"] if mode=="both" else []
        link(obj,exe,source,"-I",SRC,*extra)
        env=dict(c.env("optimize"),PATH=str(c.BOOT/"no-external-tools"),P10_TRACE=str(trace))
        env.pop("P10_COMPARE",None)
        if mode=="both":
            env["P10_COMPARE"]="1"
        _,obs,_,err=c.run([exe,"emit-llvm",b.SOURCE,*b.FLAGS],env,cwd=c.BOOT,timeout=900,capture=True)
        assert obs[:2]==[0,ref["output"]],(obs,err[-500:])
        for line in err.decode().splitlines():
            key,*args=line.split()
            if key.isdigit():
                assert list(map(int,[key,*args]))==[ref[x] for x in ("count","requested","peak","final")]
            else:
                result[key]=list(map(int,args))
        assert trace.stat().st_size==old["count"]*24
        print(mode,err.decode().strip(),flush=True)
    assert result["compared"][0]==old["count"] and result["P10"]==[new["seen"],new["matched"]]
    assert result["baseline"][1]==old["peak"] and result["candidate"][2]==new["peak"]
    c.save(OUT/"curve.json",dict(samples=result,objects=objects,output=old["output"],
        counter=lab.sha(SRC/"curve.c"),recipe=lab.sha(Path(__file__)),probe=lab.sha(b.alloc.PROBE)))


if __name__=="__main__":
    with c.lock(wait=True),tempfile.TemporaryDirectory(dir=ROOT) as folder:
        compare(Path(folder))
