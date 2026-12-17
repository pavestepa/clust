"""Reconcile both global peaks and the allocation windows around planning."""
from pathlib import Path

import lab
import p9_peaks
import p11_build as build
from p11_scan import OUT, PINNED, ROOT, SRC, SITES, bench, c, link, m, p, prev

WINDOWS = {977: "build planning inputs", 3943: "plan", 65536 + 977: "release planning inputs",
           980: "lower ABI", 982: "generate LLVM"}
COLUMNS = "site first_request_excluded last_request requested entry peak exit builders lowers prunes".split()


def inputs():
    return dict(recipe=lab.sha(Path(__file__)), counter=lab.sha(p.SRC / "peak.c"),
                windows=lab.sha(SRC / "phases.c"), sites=lab.sha(SITES),
                sharing=lab.sha(prev.SRC / "share.c"), guard=lab.sha(SRC / "reuse.c"))


def totals():
    return {"p10": c.read(prev.OUT / "allocations.json")["both"][bench.FULL],
            "p10_reuse": c.read(OUT / "allocations.json")["p10_reuse"][bench.FULL]}


def modules():
    return {"p10": (prev.ROOT / "cold/driver.ll", PINNED["p10"]),
            "p10_reuse": (ROOT / "p10/driver.ll", c.read(OUT / "build.json")["variants"]["p10"]["ir"])}


def profile(name, module, digest, ref):
    root = ROOT / ("detail-" + name)
    root.mkdir(exist_ok=True, parents=True)
    obj = root / "profile.o"
    old = prev.ROOT / "detail"
    expected = dict(ir=digest)
    if name == "p10" and (old / "profile.o").exists():
        # Reuse the separately recorded P10 call-site object without overwriting it.
        info = c.read(old / "instrument.json")
        assert info["object"] == c.read(prev.OUT / "peak.json")["object"]
        obj = old / "profile.o"
    else:
        p.instrument(root, module, expected)
        info = c.read(root / "instrument.json")
    assert info["input"] == expected and info["sites"] == lab.sha(SITES)
    assert info["object"] == lab.sha(obj) and info["header"] == lab.sha(obj.parent / "sites.h")
    entries = [i for i, row in p.sites().items() if row["file"] == "driver.cl"]
    (root / "phases.h").write_text("static const unsigned char driver[SITES+1] = {\n"
        + "".join(f"    [{i}]=1,\n" for i in entries) + "};\n")
    link(obj, root / "profile", "-I", root, "-I", obj.parent,
         SRC / "phases.c", *build.sources("p10"))
    lines = p.trace(root, bench.FULL, bench.paths()[bench.FULL], ref).read_text().splitlines()
    print(name, [x for x in lines if x.startswith(("K ", "W "))], flush=True)
    return dict(**info, binary=lab.sha(root / "profile"), lines=lines)


def verify():
    receipt = c.read(OUT / "peak.json")
    assert receipt["inputs"] == inputs()
    refs = totals()
    sites = p.sites()
    snapshots, windows, owners, stack = {}, {}, [], []
    for arm, (_, digest) in modules().items():
        case = receipt["cases"][arm]
        assert case["input"] == dict(ir=digest) and case["sites"] == lab.sha(SITES)
        lines = [x for x in case["lines"] if not x.startswith("W ")]
        if arm == "p10":
            assert lines == c.read(prev.OUT / "peak.json")["lines"]
        snap, parts = p9_peaks.parse(lines, refs[arm], sites)
        snapshots[arm] = snap
        stack.extend(dict(arm=arm, **sites[int(i)]) for i in snap["stack"].split())
        for row in sorted(parts["O"], key=lambda x: -x[2]):
            site = sites[row[0]]
            owners.append(dict(arm=arm, **dict(zip(p9_peaks.COLUMNS, row)),
                file=site["file"], line=site["line"], expression=site["expression"]))
        table = windows[arm] = []
        for line in case["lines"]:
            if not line.startswith("W "):
                continue
            values = list(map(int, line.split()[1:]))
            assert len(values) == len(COLUMNS) and min(values) >= 0
            row = dict(zip(COLUMNS, values))
            assert row["first_request_excluded"] <= row["last_request"] <= refs[arm]["count"]
            assert max(row["entry"], row["exit"]) <= row["peak"] <= snap["peak"]
            count = row["last_request"] - row["first_request_excluded"]
            table.append(dict(arm=arm, stage=WINDOWS[row["site"]], count=count, **row))
        assert [x["site"] for x in table] == list(WINDOWS)
        assert max(x["peak"] for x in table) == snap["peak"]
        for left, right in zip(table, table[1:]):
            assert left["last_request"] <= right["first_request_excluded"]
        for j in (0, 1):
            assert table[j]["exit"] == table[j+1]["entry"]
            assert table[j]["last_request"] == table[j+1]["first_request_excluded"]
    old, new = windows.values()
    before, after = refs.values()
    decision = after["decisions"]
    for row, n in [(old[0], len(decision)), (new[0], decision.count("0"))]:
        assert row["builders"] == row["lowers"] == row["prunes"] == n
    for field in ("count", "requested"):
        assert old[0][field] - new[0][field] == before[field] - after[field]
        assert [x[field] for x in old[1:]] == [x[field] for x in new[1:]]
    assert old[0]["entry"] == new[0]["entry"] and old[2]["exit"] == new[2]["exit"]
    for a, b in zip(old[3:], new[3:]):
        assert all(a[k] == b[k] for k in ("entry", "peak", "exit"))
    for name, rows in (("phases", old + new), ("peak-owners", owners), ("peak-stack", stack)):
        m.write_csv(OUT / (name + ".csv"), rows)
    print("Peak sites", {arm: sites[snap["site"]]["expression"] for arm, snap in snapshots.items()})


if __name__ == "__main__":
    with c.lock(wait=True):
        refs = totals()
        cases = {name: profile(name, path, digest, refs[name])
                 for name, (path, digest) in modules().items()}
        c.save(OUT / "peak.json", dict(inputs=inputs(), cases=cases))
        verify()
