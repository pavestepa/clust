"""Specialize immutable graph sharing at one reviewed append boundary in frozen IR."""
from concurrent.futures import ThreadPoolExecutor
import p9_cold as cold
from p10_build import *

PARENTS={"round":IR,"cold":cold.MODULE}
PINNED={"round":"e6f1b508f7405c54f659c63969d41e665d4752a29dc2ca8ac6194492e3424e00",
        "cold":"f4a71c9c6677a1a60a187a8dead7aba854effa33c1afb476ad4745eb9d5fd6ce"}
DECL=b"\ndeclare ptr @p10_equal(ptr, ptr)\n"
OLD=b"call_ok4329:\n  store i8 %t4328, ptr %l355\n  br label %b533\n"
NEW=("""
call_ok4329:
  store i8 %t4328, ptr %l355
  %p10.source = call ptr @p10_equal(ptr %a4, ptr %t4326)
  %p10.found = icmp ne ptr %p10.source, null
  br i1 %p10.found, label %p10.share, label %b533
p10.share:
  %p10.base = load ptr, ptr %t4326
  %p10.length = getelementptr { ptr, i64, i64 }, ptr %t4326, i32 0, i32 1
  %p10.count = load i64, ptr %p10.length
  %p10.index = sub nuw i64 %p10.count, 1
  %p10.dest = getelementptr GRAPH, ptr %p10.base, i64 %p10.index
  %p10.checked = load GRAPH, ptr %p10.source
  %p10.borrowed = insertvalue GRAPH %p10.checked, i64 0, 16
  call i8 @clust.f3920(ptr %fault, ptr %p10.dest)
  store GRAPH %p10.borrowed, ptr %p10.dest
  %p10.failed = load i1, ptr %fault
  br i1 %p10.failed, label %b1248, label %b533
""".lstrip().replace("GRAPH",GRAPH)).encode()


def body(ir,signature):
    at=ir.index(signature)
    return ir[at:ir.index(b"\n}",at)]


def proof(ir):
    validate_layout(ir)
    row=p.sites()[3729]
    assert (row["function"],row["block"],row["target"],row["expression"])==("328","532","1573","physical.push(f)")
    candidate=body(ir,b"define internal { ptr, i64, i64 } @clust.f328(")
    assert lab.digest(candidate)=="a7702b2ab9955aa6b8ba45b0ef5f700f00be49ce1de5586fbe346d629ebe6cd7"
    assert candidate.count(OLD)==1 and b"@p10_" not in ir
    assert b"  %t4328 = call i8 @clust.f1573(ptr %fault, ptr %t4326," in candidate
    assert b"br i1 %t4329, label %b1248, label %call_ok4329" in candidate
    # Neither a direct escape nor another caller can extend the physical
    # graphs' lifetime in either reviewed module. Both return to the emitter.
    assert ir.count(b"@clust.f328(")==3 and ir.count(b"@clust.f329(")==2
    for func,expected in [(329,"9bb6406505625c47347d3c3b886e161afd85e09823b6c12ee5b3c3f7df5e890d"),
        (376,"dc79db046ed8352e6b47b8f05cbfcae5607c12b3b223a42f968b605518653477"),
        (377,"b3be773cc7218fa6b77586d773775abce525b15e5ebd9c6e5438f3f504778262"),
        (1573,"4f03cae8fa7e4b00434137dff939206e30aebe7b912fb9e6ffe36f18b876c8ae"),
        (3920,"b2d33cebcdcd2845d24bc819f61ea081ec1678b315a990daa9e691e3f6da9eaf")]:
        result=V if func==329 else "i8"
        assert lab.digest(body(ir,f"define internal {result} @clust.f{func}(".encode()))==expected
    glue=body(ir,b"define internal i8 @clust.f3920(")
    mask=list(map(int,re.findall(rb" = and i64 %mask\d+, (\d+)",glue)))
    assert mask==[4,16,32,64,128,256,512,1024,16384,32768] and sum(mask)==51188
    assert glue.count(b"call i8 @clust.f")==len(mask)
    assert b"call i8 @clust.f3920(ptr %fault, ptr %slot)" in body(ir,b"define internal i8 @clust.f1517(")
    assert all(x not in ir for x in (b"@clust_shared",b"@clust_weak",b"@clust_task"))
    return candidate


def rewrite(ir,parent):
    # This gate intentionally fails closed on a different program, compiler
    # revision, generated cleanup convention, effect contract or call graph.
    assert lab.digest(ir)==PINNED[parent]
    before=proof(ir)
    after=before.replace(OLD,NEW)
    changed=ir.replace(before,after,1)+DECL
    assert changed[:-len(DECL)].replace(NEW,OLD,1)==ir
    return changed


def folder(parent):
    return ROOT/parent


def emit(parent):
    path=folder(parent)
    path.mkdir(parents=True,exist_ok=True)
    (path/"driver.ll").write_bytes(rewrite(PARENTS[parent].read_bytes(),parent))


def binary(job):
    parent,probe=job
    path=folder(parent)
    exe=path/("probe" if probe else "driver")
    ir=path/"driver.ll"
    if probe:
        data=ir.read_bytes()
        assert b"@malloc(" not in data and b"@calloc(" not in data
        ir=path/"probe.ll"
        ir.write_bytes(data.replace(b"@realloc(",b"@probe_realloc(").replace(b"@free(",b"@probe_free("))
        del data
    obj=exe.with_suffix(".o")
    assemble(ir,obj)
    link(obj,exe,SRC/"share.c",*([b.alloc.PROBE,"-DP10_AUDIT"] if probe else []))
    if probe:
        ir.unlink()
    print("assembled",exe,flush=True)


def inputs():
    return dict(recipe=lab.sha(Path(__file__)),guard=lab.sha(SRC/"share.c"),layout=lab.sha(SRC/"layout.h"),
                adapter=lab.sha(c.BOOT/"io.c"),probe=lab.sha(b.alloc.PROBE),sites=lab.sha(SITES),
                parent=lab.sha(r.OUT/"plan.json"),cold=lab.sha(cold.DEST/"build.json"))


def receipt():
    base=frozen()
    other=c.read(cold.DEST/"build.json")
    assert other["binary"]==lab.sha(cold.EXE) and other["ir"]==c.digest(cold.MODULE)
    results={}
    for parent,prior in (("round",base),("cold",other)):
        path=folder(parent)
        assert PINNED[parent]==prior["ir"]
        ir=path/"driver.ll"
        assert ir.read_bytes()==rewrite(PARENTS[parent].read_bytes(),parent)
        results[parent]=dict(base=prior["binary"],binary=lab.sha(path/"driver"),
            probe=lab.sha(path/"probe"),object=lab.sha(path/"driver.o"),ir=c.digest(ir),
            ir_bytes=ir.stat().st_size,bytes=(path/"driver").stat().st_size)
    return dict(inputs=inputs(),variants=results,parents=PINNED)


def build():
    frozen()
    with ThreadPoolExecutor(max_workers=2) as pool:
        for parent in PARENTS:
            emit(parent)
            list(pool.map(binary,[(parent,False),(parent,True)]))
    c.save(OUT/"build.json",receipt())


if __name__=="__main__":
    with c.lock():
        build()
