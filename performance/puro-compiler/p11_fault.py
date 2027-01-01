"""Exercise rejection, retry, partial ownership, and explain output on the P11 path."""
from pathlib import Path

import lab
from p10_fault import adapt
import p11_build as build
import p11_measure as mm
from p11_scan import OUT, ROOT, SRC, assemble, b, bench, c, link, prev

CASES = ("todo-pg/emit-llvm", "router/renamed/emit-llvm", "router/reordered/emit-llvm")
EVENTS = ("forced", "abi", "driver", "built", "borrowed", "declined")
ALLOC = ("count", "requested", "peak", "final")
MODES = ("off", "analyze", "optimize")


def instrument():
    path = ROOT / "p10/driver.ll"
    assert c.digest(path) == c.read(OUT / "build.json")["variants"]["p10"]["ir"]
    # Enter the existing fallback blocks without replacing their implementations.
    ir = adapt(path.read_bytes(), b"define internal { ptr, i64, i64 } @clust.f329(",
        b"  br i1 %t138, label %b67, label %b68", b"""  %p11.abi = call i32 @p11_force(i32 1)
  %p11.valid = icmp eq i32 %p11.abi, 0
  %p11.accept = and i1 %p11.valid, %t138
  br i1 %p11.accept, label %b67, label %b68""")
    ir = adapt(ir, b"define internal i32 @clust.f5(",
        b"  br i1 %t10340, label %b489, label %b490", b"""  %p11.emit = call i32 @p11_force(i32 2)
  %p11.retry = icmp ne i32 %p11.emit, 0
  %p11.rejected = or i1 %p11.retry, %t10340
  br i1 %p11.rejected, label %b489, label %b490""")
    ir = adapt(ir, b"define internal i8 @clust.f658(",
        b"call_ok614:\n  store i8 %t613, ptr %l108", b"""call_ok614:
  %p11.admitted = zext i1 %p11.found to i32
  %p11.trip = call i32 @p11_push(i32 %p11.admitted)
  %p11.failed = icmp ne i32 %p11.trip, 0
  store i1 %p11.failed, ptr %fault
  br i1 %p11.failed, label %b337, label %p11.success
p11.success:
  store i8 %t613, ptr %l108""")
    # Only the outer C export reports the synthetic unwind as an exit code.
    ir = adapt(ir, b"define i32 @clust_frontend()", b"  call void @abort()\n  unreachable",
               b"  ret i32 119")
    tmp = ROOT / "fault.ll"
    tmp.write_bytes(build.probe_ir(ir) + b"\ndeclare i32 @p11_force(i32)\ndeclare i32 @p11_push(i32)\n")
    del ir
    assemble(tmp, ROOT / "fault.o")
    tmp.unlink()
    link(ROOT / "fault.o", ROOT / "fault", *build.sources("p10"), SRC / "fault.c",
         b.alloc.PROBE, "-DP11_FORCE", "-DP10_AUDIT")


def recover(key, path, normal):
    args = ["emit-llvm", path, *b.FLAGS]
    env = dict(c.env("off"), PATH=str(c.BOOT / "no-external-tools"))
    _, off = c.run([mm.BINS["p9"], *args], env)
    assert off[0] == 0 and off[2] == lab.digest(b"") and off[1] != normal
    rows = []
    for mode in range(6):
        env = dict(c.env("optimize"), PATH=str(c.BOOT / "no-external-tools"),
                   MallocScribble="1", PURO_P11_FORCE=str(mode))
        _, obs, _, err = c.run([ROOT / "fault", *args], env, capture=True)
        assert obs[0] == (119 if mode == 3 else 0), (key, mode, obs, err[:250])
        stats, physical, events = sorted(err.decode().splitlines())
        assert physical.startswith("P10 ") and events.startswith("events ")
        row = dict(zip(ALLOC, map(int, stats.split())))
        row.update(zip(EVENTS, map(int, events.split()[1:])))
        rows.append(dict(**row, status=obs[0], output=obs[1], physical=physical))
    print("Recovery", key, flush=True)
    return dict(off=off[1], rows=rows)


def explanations(paths):
    results = {}
    for key in (*CASES, "generic/64/emit-llvm", "chain/256/emit-llvm"):
        args = ["emit-llvm", paths[key], *b.FLAGS]
        results[key] = {}
        for mode in MODES:
            env = dict(c.env(mode), CLUST_PURO_EXPLAIN="1", PATH=str(c.BOOT / "no-external-tools"))
            samples = {}
            for name, exe in mm.BINS.items():
                _, obs = c.run([exe, *args], env)
                samples[name] = obs
            assert len(set(map(tuple, samples.values()))) == 1, (key, mode, samples)
            results[key][mode] = samples
    return results


def inputs():
    return dict(recipe=lab.sha(Path(__file__)), hook=lab.sha(SRC / "fault.c"),
                guard=lab.sha(SRC / "reuse.c"), physical=lab.sha(prev.SRC / "share.c"),
                build=lab.sha(OUT / "build.json"), probe=lab.sha(b.alloc.PROBE))


def verify():
    receipt = c.read(OUT / "recovery.json")
    assert receipt["inputs"] == inputs() and set(receipt["cases"]) == set(CASES)
    refs = mm.controls()["p10"]
    compare = c.read(OUT / "allocations.json")["p10_reuse"]
    for key, case in receipt["cases"].items():
        baseline, optimized = refs[key], compare[key]
        decisions = optimized["decisions"]
        seen, matched = baseline["seen"], baseline["matched"]
        assert seen > matched > 0 and case["off"] != baseline["output"]
        assert len(case["rows"]) == 6 and "0" in decisions and "1" in decisions
        for mode, row in enumerate(case["rows"]):
            assert row["forced"] == mode and 0 < row["peak"] <= row["requested"] and row["final"] == 0
            assert row["status"] == (119 if mode == 3 else 0)
            expected = case["off"] if mode in (1, 2) else baseline["output"]
            assert row["output"] == (lab.digest(b"") if mode == 3 else expected)
            decisions_used = decisions
            if mode == 3:
                stop = max(decisions.index("1"), decisions.index("0")) + 1
                decisions_used = decisions[:stop]
            denied = decisions.count("1") if mode == 4 else int(mode == 5)
            assert row["declined"] == denied
            assert row["built"] == decisions_used.count("0") + denied
            assert row["borrowed"] == decisions_used.count("1") - denied
            assert row["abi"] == [1, 1, 2, 0, 1, 1][mode] and row["driver"] == int(mode != 3)
            factor = [1, 2, 2, 0, 1, 1][mode]
            assert row["physical"] == f"P10 {factor * seen} {factor * matched}"
            if mode in (0, 4):
                ref = baseline if mode == 4 else optimized
                assert all(row[field] == ref[field] for field in ALLOC)
            if mode == 5:
                assert optimized["count"] < row["count"] < baseline["count"]
    assert set(receipt["explain"]) == {*CASES, "generic/64/emit-llvm", "chain/256/emit-llvm"}
    for key, modes in receipt["explain"].items():
        assert set(modes) == set(MODES)
        for mode, samples in modes.items():
            assert set(samples) == set(mm.BINS) and len(set(map(tuple, samples.values()))) == 1
            status, out, err = samples["p9"]
            assert status == 0 and (err == lab.digest(b"")) == (mode == "off")
            if mode == "optimize":
                assert out == refs[key]["output"]
            if mode == "off" and key in CASES:
                assert out == receipt["cases"][key]["off"]
    print("Verified 18 recovery runs and 15 explanation comparisons across four binaries")


if __name__ == "__main__":
    with c.lock(wait=True):
        instrument()
        paths = bench.paths()
        refs = mm.controls()["p10"]
        cases = {k: recover(k, paths[k], refs[k]["output"]) for k in CASES}
        c.save(OUT / "recovery.json", dict(inputs=inputs(), binary=lab.sha(ROOT / "fault"),
                                         cases=cases, explain=explanations(paths)))
        verify()
