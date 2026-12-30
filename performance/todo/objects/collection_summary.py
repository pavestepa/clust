"""Validate the M7+ collection study and print tables from its saved rotations."""
import json
from pathlib import Path
from statistics import median
import sys

from puro_summary import med, paired
from puro_routes import ROUTES, COUNTS

NETWORK = ("candidate", "m6", "objects", "clust", "hyper", "arm64")


def read(path):
    return json.loads(path.read_text())


def groups(data, width=0):
    stage = data["stage"]
    if width:
        modes = NETWORK
        rows = [r for r in data["samples"] if r["threads"] == width]
        rounds = data["rounds"]
    else:
        modes = ["candidate", "m6", "objects", "flat", "flat_current"]
        if stage > 7:
            modes.append(f"m{stage-1}")
        rows = data["batch"]["samples"]
        rounds = 120
    assert len(rows) == rounds * len(modes)
    grouped = {mode: [r for r in rows if r["mode"] == mode] for mode in modes}
    for group in grouped.values():
        assert [r["round"] for r in group] == list(range(1, rounds + 1))
        if width:
            assert sorted(r["position"] for r in group) == sorted(list(range(18)) * (rounds // 18))
    if not width:
        order = [r["mode"] for r in rows]
        for mode in modes:
            for i in range(len(modes)):
                assert order[i::len(modes)].count(mode) == rounds // len(modes)
    return grouped


def validate(data, original, previous, counts):
    stage = data["stage"]
    assert data["rounds"] == 36 and len(data["samples"]) == 36 * 18
    assert data["m6_compiler"] == original["compiler"]
    for field in ("p0", "runtime", "handler", "cycles", "generators", "connections"):
        assert data[field] == original[field]
    for old, new in ((original, data), (original["batch"], data["batch"])):
        for mode, digest in old["files"].items():
            if mode != "m5":
                assert new["files"]["m6" if mode == "candidate" else mode] == digest
    app = data["batch"]
    for field in ("input_sha256", "response_sha256", "mutation_sha256", "mutation_requests", "requests"):
        assert app[field] == original["batch"][field]
    for i in range(1, stage + 1):
        assert any(f" M{i} " in rule for rule in app["rules"])
    assert data["rules"] == original["rules"]
    assert app["files"][f"m{stage-1}"] == previous["batch"]["files"]["candidate"]
    if stage > 7:
        assert data["compiler"] == previous["compiler"]
    for r in data["samples"]:
        assert r["requests"] == 7 * data["cycles"]
        assert r["rps"] == round(r["requests"] * 1e9 / r["elapsed_ns"])
        assert 0 < r["p50_us"] <= r["p95_us"] <= r["p99_us"]
    for r in app["samples"]:
        assert r["rps"] == round(app["requests"] * 1000 / r["elapsed_ms"])
    assert all(r["live_bytes"] == 0 for r in app["allocations"].values())
    probe = counts["collection"]
    assert probe["vector_alloc"] == app["allocations"]["candidate"]["calls"]
    assert probe["slots.found"] == probe["slots.release"]
    assert counts["point"]["vector_alloc"] == 0
    assert counts["point_requests"] == 7 * data["cycles"]
    assert counts["collection_requests"] == app["requests"]


def collection(stages):
    print("## Full collection API\n")
    print("Median replies per second. Paired percentage changes use 95% bootstrap intervals. "
          "The previous build is the preceding cumulative stage in the same rotation.\n")
    print("| Stage | Candidate | M6 | OOP | Frozen flat | Same-stage flat | vs previous | vs frozen flat | vs same-stage flat |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|---:|")
    for data in stages:
        n = data["stage"]
        g = groups(data)
        values = " | ".join(f"{med(g[k]):,.0f}" for k in ("candidate", "m6", "objects", "flat", "flat_current"))
        diffs = " | ".join(paired(g["candidate"], g[k]) for k in (f"m{n-1}", "flat", "flat_current"))
        print(f"| M{n} | {values} | {diffs} |")
    print("\n## Collection storage and guard counts\n")
    print("The storage probe counts vector heap allocation calls and requested bytes. "
          "It excludes stack buffers and the fixed slab. RSS is the median peak of the timed processes.\n")
    print("| Stage | Heap calls | Requested bytes | Peak live heap bytes | Peak RSS MiB | Stack binds | Digit fast path | Slot claims | Heap fallbacks from pool |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|---:|")
    for data in stages:
        g = groups(data)
        a = data["batch"]["allocations"]["candidate"]
        row = data["counts"]["collection"]
        print(f"| M{data['stage']} | {a['calls']:,} | {a['requested_bytes']:,} | {a['peak_bytes']:,} | "
              f"{med(g['candidate'], 'peak_rss_bytes') / 2**20:.2f} | {row['bind']:,} | "
              f"{row['digits.finish']:,} | {row['slots.found']:,} | {row['slots.fallback']:,} |")


def routes(stages, profile):
    print("\n## Diagnostic time by operation\n")
    print("Median total microseconds per request class over a complete replay. "
          "The last row uses the final compiler stage on the flat source. "
          "Totals use the median of each run's sum.\n")
    assert list(profile["routes"].values()) == list(COUNTS)
    assert profile["response_sha256"] == stages[-1]["batch"]["response_sha256"]
    assert profile["input_sha256"] == stages[-1]["batch"]["input_sha256"]
    print("| Build | Create | Get | Set flag | Rename | Delete | List | Total |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|")
    for name in profile["files"]:
        rows = [s for s in profile["samples"] if s["mode"] == name]
        assert [r["round"] for r in rows] == list(range(1, profile["rounds"] + 1))
        rows = [r["ns"] for r in rows]
        times = " | ".join(f"{median(r[key] for r in rows) / 1000:,.1f}" for key in ROUTES)
        print(f"| {name} | {times} | {median(sum(r.values()) for r in rows) / 1000:,.1f} |")
    for data in stages:
        assert profile["files"][f"m{data['stage']}"] == data["batch"]["ir"]
    assert profile["files"]["flat_current"] == stages[-1]["batch"]["flat_ir"]


def confirm(rows):
    assert len(rows) == 240 * 4
    m = {name: [r for r in rows if r["mode"] == name] for name in ("candidate", "m6", "flat", "flat_current")}
    for group in m.values():
        assert [r["round"] for r in group] == list(range(1, 241))
        assert sorted(r["position"] for r in group) == sorted(list(range(4)) * 60)
        assert all(r["rps"] == round(20992 * 1000 / r["elapsed_ms"]) for r in group)
    print("\n## Independent confirmation\n")
    print("The 240 additional rounds use the same binaries and input. "
          "Each order is also run in reverse to balance adjacent launches. "
          "These samples are reported separately from the stage comparisons.\n")
    print("| Build | Median RPS | M10 vs build |")
    print("|---|---:|---:|")
    for label, (key, group) in zip(("M10", "M6", "Frozen flat", "Same-stage flat"), m.items()):
        change = paired(m["candidate"], group) if key != "candidate" else "—"
        print(f"| {label} | {med(group):,.0f} | {change} |")


def pressure(data):
    print("\n## Live set sensitivity\n")
    print("Independent 20,480-request streams without lists or missing reads. "
          "Each run includes 4,096 inserts. Delete batches change the number of "
          "simultaneous live rows. Median replies per second over 48 rounds.\n")
    print("| Live rows | M6 | M9 | M10 | Same-stage flat | M10 vs M9 | M10 vs flat | Pool claims | M10 heap calls |")
    print("|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
    assert [r["live"] for r in data] == [16, 256, 4096]
    for run in data:
        assert len(run["samples"]) == 4 * 48 and run["requests"] == 20480
        for row in run["samples"]:
            assert row["rps"] == round(1000 * run["requests"] / row["elapsed_ms"])
        rows = [[r for r in run["samples"] if r["mode"] == k] for k in ("m6", "m9", "candidate", "flat_current")]
        for group in rows:
            assert [r["round"] for r in group] == list(range(1, 49))
        counts = run["counts"]
        assert counts["slots.found"] == counts["slots.release"]
        assert counts["slots.found"] + counts["slots.fallback"] == 4096
        alloc = run["allocations"]["candidate"]
        assert alloc["calls"] == counts["vector_alloc"] and not alloc["live_bytes"]
        values = " | ".join(f"{med(group):,.0f}" for group in rows)
        print(f"| {run['live']:,} | {values} | {paired(rows[2], rows[1])} | {paired(rows[2], rows[3])} | "
              f"{counts['slots.found']:,} | {alloc['calls']:,} |")


def sockets(stages):
    print("\n## Socket throughput\n")
    print("Median replies per second with paired changes relative to the frozen P0 server.\n")
    print("| Stage | Threads | Candidate | M6 | OOP | P0 | Hyper | ARM64 | vs P0 |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|---:|")
    for data in stages:
        for width in (1, 2, 4):
            g = groups(data, width)
            values = " | ".join(f"{med(g[k]):,.0f}" for k in NETWORK)
            print(f"| M{data['stage']} | {width} | {values} | {paired(g['candidate'], g['clust'])} |")
    print("\n## Socket latency and resource use\n")
    print("Median per-run p99 in milliseconds, peak RSS in MiB and server CPU in milliseconds.\n")
    print("| Stage | Threads | Candidate | M6 | OOP | P0 | Hyper | ARM64 |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|")
    for data in stages:
        for width in (1, 2, 4):
            g = groups(data, width)
            values = " | ".join(f"{med(g[k], 'p99_us') / 1000:.3f} / {med(g[k], 'peak_rss_bytes') / 2**20:.2f} / "
                                f"{med(g[k], 'server_cpu_ms'):.1f}" for k in NETWORK)
            print(f"| M{data['stage']} | {width} | {values} |")


def main(directory):
    if not __debug__:
        raise RuntimeError("Enable assertions")
    original = read(directory.parent / "todo-lifetimes/m6.json")
    stages = []
    for stage in range(7, 11):
        data = read(directory / f"m{stage}.json")
        counts = read(directory / f"m{stage}-counts.json")
        assert data["stage"] == stage
        validate(data, original, stages[-1] if stages else original, counts)
        data["counts"] = counts
        stages.append(data)
    collection(stages)
    routes(stages, read(directory / "routes.json"))
    confirm(read(directory / "confirmation.json"))
    pressure(read(directory / "pressure.json"))
    sockets(stages)


if __name__ == "__main__":
    main(Path(sys.argv[1]))
