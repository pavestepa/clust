"""Compose three reviewed transformations on rounded P8 and instrument each cell."""
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import re

import lab
import p11_build as reuse
import p11_scan as prior
from p10_build import IR, BASE, assemble, b, bench, c, link, m, r
from p11_scan import COLD, COMBINED, prev, share

ROOT = lab.OUT / "p13"
OUT = Path(os.environ.get("PURO_P13_DIR", m.BASE / "p13")).resolve()
SRC = lab.HERE / "p13"
LIFETIME, SHARE, REUSE = 1, 2, 4
ARMS = ("base", "p9", "p10", "p9_10", "p11", "p9_11", "p10_11", "p9_10_11")
PARENTS = {0: IR, 1: COLD, 2: prev.ROOT / "round/driver.ll", 3: COMBINED,
           5: prior.ROOT / "p9/driver.ll", 7: prior.ROOT / "p10/driver.ll"}
NEW = (4, 6)
INPUTS = (r.OUT / "plan.json", share.cold.DEST / "build.json",
          prev.OUT / "build.json", prior.OUT / "build.json")


def folder(mask):
    return ROOT / ARMS[mask]


def driver(mask):
    if mask == 0:
        return BASE
    return (PARENTS[mask].parent if mask in PARENTS else folder(mask)) / "driver"


def records():
    p8, p9, p10, p11 = map(c.read, INPUTS)
    assert p9["ir"] == share.PINNED["cold"] and p8["build"]["ir"] == share.PINNED["round"]
    assert p10["parents"] == share.PINNED and p11["parents"] == prior.PINNED
    assert set(p9["policy"]["changes"]) == {"5", "6", "631"}
    assert p11["inputs"] == reuse.inputs()
    return {0: p8["build"], 1: p9, 2: p10["variants"]["round"], 3: p10["variants"]["cold"],
            5: p11["variants"]["p9"], 7: p11["variants"]["p10"]}


def inputs():
    return dict(records=[lab.sha(f) for f in INPUTS], recipe=lab.sha(Path(__file__)),
        windows=lab.sha(SRC / "windows.c"), probe=lab.sha(b.alloc.PROBE),
        share=lab.sha(prev.SRC / "share.c"), guard=lab.sha(prior.SRC / "reuse.c"),
        layout=lab.sha(prev.SRC / "layout.h"), adapter=lab.sha(c.BOOT / "io.c"),
        sites=lab.sha(prior.SITES))


def transfer(base, cold):
    # Replacing exactly the three complete P9 bodies must recover the other
    # parent byte for byte, including declarations, order and all retry code.
    changes = c.read(INPUTS[1])["policy"]["changes"]
    replacements = []
    for fid, hashes in changes.items():
        key = re.compile(rb"^define internal [^\n]+ @clust\.f" + fid.encode() + rb"\(", re.M)
        pair = []
        for module, tag in ((base, "original"), (cold, "candidate")):
            match = key.search(module)
            body = share.body(module, match.group()) + b"\n}\n"
            assert lab.digest(body.split(b"\n", 1)[1]) == hashes[tag]
            pair.append(body)
        replacements.append(pair)
    assert lift(base, replacements) == cold
    return replacements


def lift(module, changes):
    for old, new in changes:
        assert module.count(old) == 1
        module = module.replace(old, new, 1)
    return module


def compose():
    prev.frozen()
    for mask, info in records().items():
        assert c.digest(PARENTS[mask]) == info["ir"]
        assert lab.sha(driver(mask)) == info["binary"]
    delta = transfer(IR.read_bytes(), COLD.read_bytes())
    # P10 writes f328. P11 writes f658. Neither touches a P9 function.
    for mask in NEW:
        parent = mask ^ REUSE
        base = PARENTS[parent].read_bytes()
        cold = PARENTS[parent | LIFETIME].read_bytes()
        assert lift(base, delta) == cold
        verified = reuse.rewrite(cold, "p10" if parent else "p9")
        assert verified == PARENTS[mask | LIFETIME].read_bytes()
        sig = b"define internal i8 @clust.f658("
        fn = share.body(base, sig)
        assert fn == share.body(cold, sig) and fn.count(reuse.OLD) == 1
        assert base.count(fn) == 1 and b"@p11_" not in base
        result = base.replace(fn, fn.replace(reuse.OLD, reuse.NEW), 1) + reuse.DECL
        assert lift(result, delta) == verified
        if parent:
            assert share.rewrite(IR.read_bytes(), "round") == base
            # Verify the other composition order independently.
            other = (folder(REUSE) / "driver.ll").read_bytes()
            assert other.count(share.OLD) == 1
            reverse = other[:-len(reuse.DECL)].replace(share.OLD, share.NEW, 1) + share.DECL + reuse.DECL
            assert reverse == result
        folder(mask).mkdir(parents=True, exist_ok=True)
        (folder(mask) / "driver.ll").write_bytes(result)
        del base, cold, verified, result
        print("Verified", ARMS[mask], flush=True)


def source(mask):
    return PARENTS.get(mask, folder(mask) / "driver.ll")


def instrument(ir, mask):
    # The two mutually exclusive generate calls enter the same phase.
    fn = share.body(ir, b"define internal i8 @clust.f376(")
    assert lab.digest(fn) == "dc79db046ed8352e6b47b8f05cbfcae5607c12b3b223a42f968b605518653477"
    hooks = [(1, b"%t1269 = call i8 @clust.f658("),
             (2, b"%t1596 = call { ptr, i64, i64 } @clust.f329("),
             (3, b"%t1985 = call i8 @clust.f377("), (3, b"%t2025 = call i8 @clust.f377(")]
    after = fn
    for stage, call in hooks:
        assert fn.count(call) == 1
        after = after.replace(call, f"call void @p13_mark(i32 {stage})\n  ".encode() + call)
    ir = ir.replace(fn, after, 1)
    finish = b"%t11781" if mask & LIFETIME else b"%t11655"
    call = finish + b" = call { ptr, i64 } @clust.f1178("
    assert ir.count(call) == 1 and ir.count(b"@clust.f1178(") == 2
    ir = ir.replace(call, b"call void @p13_mark(i32 4)\n  " + call, 1)
    return reuse.probe_ir(ir) + b"\ndeclare void @p13_mark(i32)\n"


def sources(mask):
    return ([prev.SRC / "share.c"] if mask & SHARE else []) + (
        [prior.SRC / "reuse.c"] if mask & REUSE else [])


def compile_one(job):
    mask, probe = job
    work = folder(mask)
    work.mkdir(parents=True, exist_ok=True)
    file = source(mask)
    extra = []
    exe = driver(mask)
    if probe:
        exe = work / "windows"
        file = work / "windows.ll"
        file.write_bytes(instrument(source(mask).read_bytes(), mask))
        extra = [SRC / "windows.c", "-DP10_AUDIT", "-DP11_AUDIT"]
    else:
        assert mask in NEW
    obj = exe.with_suffix(".o")
    assemble(file, obj)
    link(obj, exe, *sources(mask), *extra)
    if probe:
        file.unlink()
    print("Compiled", exe, flush=True)


def receipt():
    return dict(inputs=inputs(), arms={name: dict(ir=c.digest(source(i)), driver=lab.sha(driver(i)),
        size=driver(i).stat().st_size, windows=lab.sha(folder(i) / "windows"))
        for i, name in enumerate(ARMS)})


def build():
    if not __debug__:
        raise RuntimeError("Run the P13 verifier with Python assertions enabled")
    compose()
    jobs = [(i, True) for i in (0, 1, 2, 4, 3, 5, 6, 7)] + [(i, False) for i in NEW]
    with ThreadPoolExecutor(max_workers=3) as pool:
        list(pool.map(compile_one, jobs))
    c.save(OUT / "build.json", receipt())


if __name__ == "__main__":
    with c.lock():
        build()
