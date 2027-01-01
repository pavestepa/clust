"""Check both new P13 combinations against the P11 retry and cleanup traces."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import lab
from p10_fault import adapt
from p11_fault import ALLOC, CASES, EVENTS, MODES
from p13_build import (ARMS, NEW, OUT, SHARE, assemble, b, bench, c, driver, folder,
                       link, prior, reuse, source, sources)


def inputs():
    return dict(build=lab.sha(OUT / "build.json"), reference=lab.sha(prior.OUT / "recovery.json"),
                script=lab.sha(Path(__file__)), hook=lab.sha(prior.SRC / "fault.c"))


def inject(mask):
    # The driver is the P8 body here. P9 uses a different branch operand.
    ir = source(mask).read_bytes()
    receipt = c.read(OUT / "build.json")["arms"][ARMS[mask]]
    assert lab.digest(ir) == receipt["ir"] and lab.sha(driver(mask)) == receipt["driver"]
    ir = adapt(ir, b"define internal { ptr, i64, i64 } @clust.f329(",
        b"  br i1 %t138, label %b67, label %b68", b"""  %p13.abi = call i32 @p11_force(i32 1)
  %p13.valid = icmp eq i32 %p13.abi, 0
  %p13.accept = and i1 %p13.valid, %t138
  br i1 %p13.accept, label %b67, label %b68""")
    ir = adapt(ir, b"define internal i32 @clust.f5(",
        b"  br i1 %t10277, label %b489, label %b490", b"""  %p13.emit = call i32 @p11_force(i32 2)
  %p13.retry = icmp ne i32 %p13.emit, 0
  %p13.rejected = or i1 %p13.retry, %t10277
  br i1 %p13.rejected, label %b489, label %b490""")
    # Trip after both kinds of descriptor are present, before the next iteration.
    ir = adapt(ir, b"define internal i8 @clust.f658(",
        b"call_ok614:\n  store i8 %t613, ptr %l108", b"""call_ok614:
  %p13.loan = zext i1 %p11.found to i32
  %p13.trip = call i32 @p11_push(i32 %p13.loan)
  %p13.failed = icmp ne i32 %p13.trip, 0
  store i1 %p13.failed, ptr %fault
  br i1 %p13.failed, label %b337, label %p13.success
p13.success:
  store i8 %t613, ptr %l108""")
    ir = adapt(ir, b"define i32 @clust_frontend()", b"  call void @abort()\n  unreachable",
               b"  ret i32 119")
    tmp = folder(mask) / "fault.ll"
    tmp.write_bytes(reuse.probe_ir(ir) + b"\ndeclare i32 @p11_force(i32)\ndeclare i32 @p11_push(i32)\n")
    del ir
    obj = tmp.with_suffix(".o")
    assemble(tmp, obj)
    tmp.unlink()
    link(obj, folder(mask) / "fault", *sources(mask), prior.SRC / "fault.c",
         b.alloc.PROBE, "-DP11_FORCE", "-DP10_AUDIT")


def recover(mask, path):
    rows = []
    for mode in range(6):
        env = dict(c.env("optimize"), PATH=str(c.BOOT / "no-external-tools"),
                   MallocScribble="1", PURO_P11_FORCE=str(mode))
        _, obs, _, err = c.run([folder(mask) / "fault", "emit-llvm", path, *b.FLAGS], env, capture=True)
        assert obs[0] == (119 if mode == 3 else 0), (path, mask, mode, obs, err[:250])
        stats, *lines = sorted(err.decode().splitlines())
        physical = lines.pop(0) if mask & SHARE else ""
        assert len(lines) == 1 and lines[0].startswith("events ")
        row = dict(zip(ALLOC, map(int, stats.split())))
        row.update(zip(EVENTS, map(int, lines[0].split()[1:])))
        rows.append(dict(**row, status=obs[0], output=obs[1], physical=physical))
    return rows


def explain(mask, path, mode):
    env = dict(c.env(mode), CLUST_PURO_EXPLAIN="1", PATH=str(c.BOOT / "no-external-tools"))
    return c.run([driver(mask), "emit-llvm", path, *b.FLAGS], env)[1]


def verify():
    receipt = c.read(OUT / "recovery.json")
    assert receipt["inputs"] == inputs() and set(receipt["arms"]) == {ARMS[i] for i in NEW}
    reference = c.read(prior.OUT / "recovery.json")
    singles = c.read(OUT / "singles.json")
    joint = c.read(OUT / "joint.json")["cases"]
    for mask in NEW:
        arm = receipt["arms"][ARMS[mask]]
        assert set(arm["cases"]) == set(CASES) and arm["explain"].keys() == reference["explain"].keys()
        for key, rows in arm["cases"].items():
            gold = reference["cases"][key]["rows"]
            cells = {**singles[key], **joint[key]}
            assert len(rows) == len(gold) == 6
            for i, (row, old) in enumerate(zip(rows, gold)):
                assert row["forced"] == i and row["final"] == 0 and 0 < row["peak"] <= row["requested"]
                assert all(row[k] == old[k] for k in (*EVENTS, "count", "requested", "status", "output"))
                assert row["physical"] == (old["physical"] if mask & SHARE else "")
                if i in (0, 4):
                    control = cells[ARMS[mask if i == 0 else mask & SHARE]]
                    assert all(row[k] == control[k] for k in ALLOC)
        for key, modes in arm["explain"].items():
            assert set(modes) == set(MODES)
            for mode in MODES:
                assert modes[mode] == reference["explain"][key][mode]["p9"]
    print("Verified 36 recovery runs and 30 explanation streams")


if __name__ == "__main__":
    with c.lock(wait=True):
        with ThreadPoolExecutor(max_workers=2) as pool:
            list(pool.map(inject, NEW))
        paths = bench.paths()
        keys = c.read(prior.OUT / "recovery.json")["explain"]
        arms = {ARMS[i]: dict(binary=lab.sha(folder(i) / "fault"),
                cases={k: recover(i, paths[k]) for k in CASES},
                explain={k: {mode: explain(i, paths[k], mode) for mode in MODES} for k in keys}) for i in NEW}
        c.save(OUT / "recovery.json", dict(inputs=inputs(), arms=arms))
        verify()
