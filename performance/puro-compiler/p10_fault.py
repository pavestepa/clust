"""Verify ABI rejection, emission retry and unwind after committing a borrow."""
import p10_share as share
from p10_build import *


def adapt(ir,signature,old,new):
    body=share.body(ir,signature)
    assert body.count(old)==1
    return ir.replace(body,body.replace(old,new),1)


def build():
    # Keep both real retry bodies, changing only the branch deciding to retry.
    ir=share.rewrite(IR.read_bytes(),"round")
    ir=adapt(ir,b"define internal { ptr, i64, i64 } @clust.f329(",
        b"  br i1 %t138, label %b67, label %b68",b"""  %p10.abi = call i32 @p10_force(i32 1)
  %p10.valid = icmp eq i32 %p10.abi, 0
  %p10.accept = and i1 %p10.valid, %t138
  br i1 %p10.accept, label %b67, label %b68""")
    ir=adapt(ir,b"define internal i32 @clust.f5(",
        b"  br i1 %t10277, label %b489, label %b490",b"""  %p10.emit = call i32 @p10_force(i32 2)
  %p10.retry = icmp ne i32 %p10.emit, 0
  %p10.rejected = or i1 %p10.retry, %t10277
  br i1 %p10.rejected, label %b489, label %b490""")
    ir=adapt(ir,b"define internal { ptr, i64, i64 } @clust.f328(",
        b"  %p10.failed = load i1, ptr %fault",b"""  %p10.trip = call i32 @p10_force(i32 3)
  %p10.pending = load i1, ptr %fault
  %p10.synthetic = icmp ne i32 %p10.trip, 0
  %p10.failed = or i1 %p10.synthetic, %p10.pending
  store i1 %p10.failed, ptr %fault""")
    # Make the exported C boundary observable only after frame cleanup.
    # All internal double-fault and allocator aborts remain fatal.
    ir=adapt(ir,b"define i32 @clust_frontend()",b"  call void @abort()\n  unreachable",
             b"  ret i32 119")
    path=ROOT/"fault.ll"
    path.write_bytes(ir.replace(b"@realloc(",b"@probe_realloc(").replace(b"@free(",b"@probe_free(")
                     +b"\ndeclare i32 @p10_force(i32)\n")
    del ir
    assemble(path,ROOT/"retry.o")
    link(ROOT/"retry.o",ROOT/"retry",SRC/"share.c",SRC/"fault.c",b.alloc.PROBE,"-DP10_AUDIT")
    path.unlink()


def controls():
    if not (ROOT/"retry").exists():
        build()
    verify_recovery()


if __name__=="__main__":
    build()


def verify_recovery():
    result={}
    paths=bench.paths()
    for key in ("todo-pg/emit-llvm","router/renamed/emit-llvm","router/reordered/emit-llvm"):
        path=paths[key]
        args=["emit-llvm",path,*b.FLAGS]
        env=dict(c.env("off"),PATH=str(c.BOOT/"no-external-tools"))
        _,off=c.run([BASE,*args],env)
        assert off[0]==0 and off[2]==lab.digest(b"")
        normal=c.read(r.OUT/"allocations.json")[key]["output"]
        assert normal!=off[1]
        cases=[]
        for point in range(4):
            env=dict(c.env("optimize"),PURO_P10_FORCE=str(point),MallocScribble="1",PATH=str(c.BOOT/"no-external-tools"))
            _,out,_,err=c.run([ROOT/"retry",*args],env,capture=True)
            assert out[0]==(119 if point==3 else 0),(key,point,out,err[:200])
            expected=[normal,off[1],off[1],lab.digest(b"")][point]
            assert out[1]==expected,(key,point,out,expected)
            stats,guard,events=sorted(err.decode().splitlines())
            count,total,peak,final=map(int,stats.split())
            forced,abi,driver,releases=map(int,events.split()[1:])
            seen,matched=map(int,guard.split()[1:])
            assert forced==point and releases==matched>0 and final==0 and 0<peak<=total
            if point==3:
                assert abi==driver==0 and matched==1
            else:
                assert abi==1+int(point==2) and driver==1
            if point in (1,2):
                assert matched==2*cases[0]["matched"] and seen==2*cases[0]["seen"]
            cases.append(dict(forced=point,abi=abi,driver=driver,matched=matched,seen=seen,
                       count=count,requested=total,peak=peak,final=final,status=out[0],output=out[1]))
        result[key]=dict(off=off[1],rows=cases)
        print("recovery",key,flush=True)
    c.save(OUT/"recovery.json",dict(cases=result,recipe=lab.sha(Path(__file__)),
        hook=lab.sha(SRC/"fault.c"),binary=lab.sha(ROOT/"retry")))
