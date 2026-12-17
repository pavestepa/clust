"""Observe the two PURO planning inputs before any reuse, on restricted P9."""
import os
from pathlib import Path

import lab
import p9_measure as mm
import p10_build as prev
import p10_share as share
from p10_build import SITES, assemble, b, bench, c, link, m, p, validate_layout

ROOT = lab.OUT / "p11"
OUT = Path(os.environ.get("PURO_P11_DIR", m.BASE / "p11")).resolve()
SRC = lab.HERE / "p11"
COLD = share.cold.MODULE
COMBINED = prev.ROOT / "cold/driver.ll"
BASES = {"p9": COLD, "p10": COMBINED}
PINNED = {"p9": share.PINNED["cold"],
          "p10": "69d733f5ac6b4f46e2a30537fcd3a76642640144d02a3f5fd901b3206d40ac8b"}


def prepare(ir, parent):
    assert lab.digest(ir) == PINNED[parent]
    validate_layout(ir)
    fn = share.body(ir, b"define internal i8 @clust.f658(")
    assert lab.digest(fn) == "ec7fae52af688ef21f8b2364de529f536b97a2ebd7e498b9d0e80b6d99ad3bf0"
    index = p.sites()
    assert [(i, int(row["target"])) for i, row in index.items() if row["function"] == "658"] == [
        (3938, 659), (3939, 1069), (3940, 1083), (3941, 777), (3942, 1573), (3943, 659)]
    assert fn.count(b"call i8 @clust.f659(") == 2 and b"@p11_" not in ir
    return fn


def hook(ir):
    fn = prepare(ir, "p9")
    after = fn
    for result, graphs, views, rebuilt in [(216, 208, 211, 0), (668, 660, 663, 1)]:
        call = f"  %t{result} = call i8 @clust.f659(".encode()
        assert fn.count(call) == 1
        check = f"  call void @p11_scan(ptr %a6, ptr %t{graphs}, ptr %t{views}, i32 {rebuilt})\n"
        after = after.replace(call, check.encode() + call)
    return ir.replace(fn, after, 1) + b"\ndeclare void @p11_scan(ptr, ptr, ptr, i32)\n"


def collect():
    ROOT.mkdir(exist_ok=True, parents=True)
    prev.frozen()
    module = ROOT / "scan.ll"
    module.write_bytes(hook(COLD.read_bytes()))
    obj = ROOT / "scan.o"
    exe = ROOT / "scan"
    assemble(module, obj)
    module.unlink()
    link(obj, exe, SRC / "scan.c", prev.SRC / "scan.c")
    results = {}
    refs = c.read(share.cold.DEST / "allocations.json")
    for key, path in bench.paths().items():
        if not key.endswith("/emit-llvm"):
            continue
        _, obs, _, err = mm.observe(exe, key, path, True)
        assert obs[:2] == [0, refs[key]["output"]], (key, obs, err[-300:])
        lines = err.decode().splitlines()
        assert lines[0].startswith("A ") and lines[1].startswith("P ")
        results[key] = dict(output=obs[1], lines=lines)
        print(key, *lines[:2], flush=True)
    c.save(OUT / "scan.json", dict(parent=PINNED["p9"], sites=lab.sha(SITES),
        recipe=lab.sha(Path(__file__)), binary=lab.sha(exe), counter=lab.sha(SRC / "scan.c"),
        fields=lab.sha(prev.SRC / "scan.c"), layout=lab.sha(prev.SRC / "layout.h"), cases=results))


if __name__ == "__main__":
    with c.lock():
        collect()
