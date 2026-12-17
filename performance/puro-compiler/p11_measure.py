"""Measure the P11 increment over restricted P9, with and without P10."""
from pathlib import Path

import c6_compare
import lab
import p9_measure as mm
import p10_measure as previous
import p11_build as build
from p11_scan import OUT, ROOT, b, bench, c, prev, share

BINS = {"p9": share.cold.EXE, "p9_reuse": ROOT / "p9/driver",
        "p10": prev.ROOT / "cold/driver", "p10_reuse": ROOT / "p10/driver"}
COMPARISONS = (("p9", "p9_reuse"), ("p10", "p10_reuse"))
ORDER = dict(zip(previous.ARMS, BINS))


def spec():
    ctrl = c.read(share.cold.DEST / "allocations.json")
    return dict(build=lab.sha(OUT / "build.json"), inputs=lab.sha(b.OUT / "plan.json"),
        scan=lab.sha(OUT / "scan.json"), recipe=lab.sha(Path(__file__)),
        flags=b.FLAGS, target="optimize", rounds=len(previous.ORDERS),
        primary="rss_bytes", secondary=["peak", "elapsed_ns", "count", "requested"],
        fields=["elapsed_ns", "rss_bytes", "user_ns", "system_ns"], warmup=list(BINS),
        orders=[[ORDER[x] for x in order] for order in previous.ORDERS],
        tasks={k: v["output"] for k, v in ctrl.items() if k.endswith("/emit-llvm")})


def verify():
    bench.verify_build()
    info = c.read(OUT / "build.json")
    assert info == build.receipt()
    for parent, candidate in COMPARISONS:
        variant = info["variants"][parent]
        assert variant["base"] == lab.sha(BINS[parent])
        assert variant["binary"] == lab.sha(BINS[candidate])


def corpus():
    source = lab.HERE / "checkpoints/c7/inventory.json"
    inv = c.read(source)
    control = c.read(b.OUT / "checks.json")["corpus"]
    assert lab.sha(source) == control["inventory"]
    results = {}
    for key, path, status in c6_compare.sources():
        assert inv[key]["source"] == lab.sha(path)
        for _, name in COMPARISONS:
            _, obs = mm.observe(BINS[name], "emit-llvm", path)
            assert obs[0] == status and obs == control["expected"][key], (name, key, obs)
            assert results.setdefault(key, obs) == obs
    assert results == control["expected"] and len(results) == 109
    c.save(OUT / "checks.json", dict(inventory=lab.sha(source), expected=results,
        build=lab.sha(OUT / "build.json"), arms=[name for _, name in COMPARISONS]))
    print("C7 corpus", len(results), "per variant", flush=True)


def admissions(key, scans):
    if key not in scans:
        assert not key.endswith("/emit-llvm")
        return ""
    lines = scans[key]["lines"]
    access = [int(x.split()[2]) for x in lines if x.startswith("R ")]
    observed = [int(x.split()[2]) for x in lines if x.startswith("G ")]
    assert observed == [int(x == 0) for x in access], key
    return "".join(map(str, observed))


def controls():
    return {"p9": c.read(share.cold.DEST / "allocations.json"),
            "p10": c.read(prev.OUT / "allocations.json")["both"]}


def profile(paths):
    scans = c.read(OUT / "scan.json")["cases"]
    data = {}
    for parent, label in COMPARISONS:
        baseline = controls()[parent]
        data[label] = {}
        for key, path in paths.items():
            ref = baseline[key]
            _, obs, _, err = mm.observe(BINS[label].with_name("probe"), key, path, True)
            assert obs[:2] == [0, ref["output"]], (key, obs, err[:200])
            stats, *events = sorted(err.decode().splitlines())
            count, total, peak, final = map(int, stats.split())
            decision = admissions(key, scans)
            expected = ["P11 " + decision] if decision else []
            if parent == "p10":
                expected.insert(0, f'P10 {ref["seen"]} {ref["matched"]}')
            assert events == expected, (key, events[:1])
            row = dict(count=count, requested=total, peak=peak, final=final, output=obs[1],
                       decisions=decision, physical=events[0] if parent == "p10" else "")
            assert final == 0 and 0 < peak <= ref["peak"] <= ref["requested"]
            for field in ("count", "requested"):
                assert (row[field] < ref[field]) if "1" in decision else (row[field] == ref[field])
            assert "1" in decision or row["peak"] == ref["peak"]
            data[label][key] = row
            if key.endswith("emit-llvm"):
                print(label, key, decision.count("1"), count, total, ref["peak"], peak, flush=True)
    c.save(OUT / "allocations.json", data)


def timed(paths, plan):
    for key, output in plan["tasks"].items():
        dest = OUT / "pairs" / (key.replace("/", "-") + ".json")
        rows = c.read(dest) if dest.exists() else []
        for j, order in enumerate([plan["warmup"], *plan["orders"]]):
            if j < len(rows):
                assert rows[j]["order"] == order and rows[j]["output"] == output
                continue
            metrics = {}
            for arm in order:
                values, obs = mm.observe(BINS[arm], key, paths[key])
                assert obs == [0, output, lab.digest(b"")], (key, arm, obs)
                metrics[arm] = values
            rows.append(dict(metrics=metrics, order=order, output=output))
            c.save(dest, rows)
            if j == plan["rounds"] or key == bench.FULL:
                print(key, j, *(f"{k} {v[0]/1e6:.2f}ms {v[1]/2**20:.2f}MiB"
                                for k, v in metrics.items()), flush=True)


def main():
    verify()
    plan = spec()
    if (OUT / "plan.json").exists():
        assert c.read(OUT / "plan.json") == plan
    else:
        c.save(OUT / "plan.json", plan)
    paths = bench.paths()
    corpus()
    profile(paths)
    timed(paths, plan)
    verify()
    assert plan == spec()


if __name__ == "__main__":
    with c.lock(wait=True):
        main()
