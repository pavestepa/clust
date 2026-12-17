"""Skip deterministic non-view MIR reconstruction in the two frozen planning loops."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import lab
import p11_scan as scan
from p10_build import GRAPH, assemble, b, bench, c, link
from p11_scan import BASES, OUT, PINNED, ROOT, SRC, prev, share

OLD = b"b109:\n  %t494 = call i8 @clust.f1069(ptr %fault, ptr %l79)"
NEW = ("""b109:
  %p11.index = load i64, ptr %l23
  %p11.stamp = load i64, ptr %stamp31
  %p11.source = call ptr @p11_reuse(ptr %a6, ptr %a4, ptr %a12, ptr %l28, i64 %p11.index, i64 %p11.stamp)
  %p11.found = icmp ne ptr %p11.source, null
  br i1 %p11.found, label %p11.borrow, label %p11.build
p11.borrow:
  %p11.checked = load GRAPH, ptr %p11.source
  %p11.loan = insertvalue GRAPH %p11.checked, i64 0, 16
  store GRAPH %p11.loan, ptr %l31
  br label %b154
p11.build:
  %t494 = call i8 @clust.f1069(ptr %fault, ptr %l79)""".replace("GRAPH", GRAPH)).encode()
DECL = b"\ndeclare ptr @p11_reuse(ptr, ptr, ptr, ptr, i64, i64)\n"


def rewrite(ir, parent):
    fn = scan.prepare(ir, parent)
    # Pin the complete modules as well as the checked entry, both retries,
    # read-only planner and drop glue. A new compiler needs a new review.
    assert ir.count(b"@clust.f1466(") == 3 and ir.count(b"@clust.f376(") == 2
    assert ir.count(b"@clust.f658(") == 2 and ir.count(b"@clust.f659(") == 3
    for target, digest in [
        (5, "c8ae9f00c2e29a79cfc7329124f8c842b531916667731c3b3906282b79221a21"),
        (1466, "7ea347a3f1e303d5332877f0181ad48ad0a12348438fe98e6752623d1b1964a0"),
        (376, "dc79db046ed8352e6b47b8f05cbfcae5607c12b3b223a42f968b605518653477"),
        (659, "5ea13cf52ca2afbbaf0b5fa1b3449771f86b2d6d45ea8766598b9b5702a2a267"),
        (1573, "4f03cae8fa7e4b00434137dff939206e30aebe7b912fb9e6ffe36f18b876c8ae"),
        (3920, "b2d33cebcdcd2845d24bc819f61ea081ec1678b315a990daa9e691e3f6da9eaf")]:
        result = "i32" if target == 5 else "i8"
        assert lab.digest(share.body(ir, f"define internal {result} @clust.f{target}(".encode())) == digest
    assert fn.count(OLD) == 1 and fn.count(b"  br label %b109\n") == 1
    assert b"b154:\n  store ptr %l28, ptr %l106\n  br label %b155\n" in fn
    assert f"  %t605 = load {GRAPH}, ptr %l31\n  store i64 0, ptr %stamp31".encode() in fn
    assert b"call i8 @clust.f1573(ptr %fault, ptr %t611," in fn
    assert b"call i8 @clust.f3920(ptr %fault, ptr %slot)" in share.body(ir, b"define internal i8 @clust.f1517(")
    assert (b"@p10_equal(" in ir) == (parent == "p10")
    patched = ir.replace(fn, fn.replace(OLD, NEW), 1) + DECL
    assert patched[:-len(DECL)].replace(NEW, OLD, 1) == ir
    return patched


def sources(parent):
    return [SRC / "reuse.c"] + ([prev.SRC / "share.c"] if parent == "p10" else [])


def probe_ir(ir):
    assert b"@malloc(" not in ir and b"@calloc(" not in ir
    return ir.replace(b"@realloc(", b"@probe_realloc(").replace(b"@free(", b"@probe_free(")


def compile_one(job):
    parent, name = job
    folder = ROOT / parent
    exe = folder / name
    module = folder / "driver.ll"
    extra = []
    if name == "probe":
        probed = probe_ir(module.read_bytes())
        module = folder / "probe.ll"
        module.write_bytes(probed)
        del probed
        extra = [b.alloc.PROBE, "-DP11_AUDIT", "-DP10_AUDIT"]
    obj = exe.with_suffix(".o")
    assemble(module, obj)
    link(obj, exe, *sources(parent), *extra)
    if name == "probe":
        module.unlink()
    print("assembled", exe, flush=True)


def inputs():
    return dict(recipe=lab.sha(Path(__file__)), scan=lab.sha(OUT / "scan.json"),
        guard=lab.sha(SRC / "reuse.c"), layout=lab.sha(prev.SRC / "layout.h"),
        sharing=lab.sha(prev.SRC / "share.c"), probe=lab.sha(b.alloc.PROBE),
        sites=lab.sha(scan.SITES), p9=lab.sha(share.cold.DEST / "build.json"),
        p10=lab.sha(prev.OUT / "build.json"))


def receipt():
    prev.frozen()
    controls = {"p9": c.read(share.cold.DEST / "build.json"),
                "p10": c.read(prev.OUT / "build.json")["variants"]["cold"]}
    variants = {}
    for parent, path in BASES.items():
        folder = ROOT / parent
        ir = folder / "driver.ll"
        assert controls[parent]["ir"] == PINNED[parent]
        assert controls[parent]["binary"] == lab.sha(path.with_name("driver"))
        assert ir.read_bytes() == rewrite(path.read_bytes(), parent)
        variants[parent] = dict(base=controls[parent]["binary"], ir=c.digest(ir),
            binary=lab.sha(folder / "driver"), probe=lab.sha(folder / "probe"),
            object=lab.sha(folder / "driver.o"), probe_object=lab.sha(folder / "probe.o"))
    return dict(parents=PINNED, variants=variants, inputs=inputs(), adapter=lab.sha(c.BOOT / "io.c"))


def build():
    if not __debug__:
        raise RuntimeError("The specialization requires Python assertions")
    prev.frozen()
    assert c.read(OUT / "scan.json")["parent"] == PINNED["p9"]
    for parent, path in BASES.items():
        folder = ROOT / parent
        folder.mkdir(exist_ok=True, parents=True)
        (folder / "driver.ll").write_bytes(rewrite(path.read_bytes(), parent))
    with ThreadPoolExecutor(max_workers=3) as pool:
        list(pool.map(compile_one, [(arm, exe) for exe in ("driver", "probe") for arm in BASES]))
    c.save(OUT / "build.json", receipt())


if __name__ == "__main__":
    with c.lock():
        build()
