"""Validate the saved rotations and print the model study tables as Markdown."""
import json
from pathlib import Path
from statistics import median
import sys

from summarize import paired

MODES = ("candidate", "objects", "clust", "hyper", "arm64")
NAMES = ("Candidate", "Clust OOP", "Clust P0", "Rust Hyper", "ARM64")


def load(directory, stage):
    data = json.loads((directory / f"m{stage}.json").read_text())
    assert data["stage"] == stage
    turns = data["rounds"]
    size = 18 if stage == 6 else 15
    assert turns > 0 and turns % size == 0 and len(data["samples"]) == size * turns
    for turn in range(1, turns + 1):
        assert sorted(row["position"] for row in data["samples"] if row["round"] == turn) == list(range(size))
    for row in data["samples"]:
        assert row["requests"] == data["cycles"] * 7
        assert row["rps"] == round(row["requests"] * 1e9 / row["elapsed_ns"])
        assert 0 < row["p50_us"] <= row["p95_us"] <= row["p99_us"]
    batch = data["batch"]
    assert len(batch["samples"]) == (144 if stage == 6 else 99) and batch["requests"] == 20992
    for row in batch["samples"]:
        assert row["rps"] == round(batch["requests"] * 1000 / row["elapsed_ms"])
    for value in batch["allocations"].values():
        assert value["live_bytes"] == 0
    return data


def groups(data, width):
    batch = width == 0
    rows = (data["batch"] if batch else data)["samples"]
    modes = ("candidate", "objects", "flat") if batch else MODES
    if data["stage"] == 6:
        modes = ("candidate", "m5", *modes[1:])
    groups = [[row for row in rows if row["mode"] == mode and row.get("threads", 0) == width]
              for mode in modes]
    turns = len(rows) // len(modes) if batch else data["rounds"]
    size = 3 * len(modes)
    for group in groups:
        assert [row["round"] for row in group] == list(range(1, turns + 1))
        if not batch:
            assert sorted(row["position"] for row in group) == sorted(list(range(size)) * (turns // size))
    return groups


def med(samples, key="rps"):
    return median(row[key] for row in samples)


def counters(directory, data):
    paths = [directory / f"m{level}-counts.json" for level in (5, 6)]
    if not any(path.exists() for path in paths):
        return
    m5, m6 = [json.loads(path.read_text()) for path in paths]
    for mode, counts in [("m5", m5), ("candidate", m6)]:
        assert counts["point_requests"] == 7 * data["cycles"]
        assert counts["collection_requests"] == data["batch"]["requests"]
        assert counts["collection"]["vector_alloc"] == data["batch"]["allocations"][mode]["calls"]
        for workload in ("point", "collection"):
            row = counts[workload]
            assert row["bind"] == row["release"] and row["spill"] == 0
    print("\n## Untimed counts\n")
    print("One server worker, including a warm-up cycle per connection, and one full collection replay. "
          "The allocation row counts calls to realloc in the emitted module. "
          "Separate handler and runtime allocations are outside this counter.\n")
    print("| Operation | Point M5 | Point M6 | Collection M5 | Collection M6 |")
    print("|---|---:|---:|---:|---:|")
    for key, name in [("vector_alloc", "Vector allocation calls"), ("bind", "Stack buffer bindings"),
                      ("assign", "Snapshot writes into stack storage"), ("release", "Stack buffer releases"),
                      ("spill", "Push or reserve spills"), ("import", "Bulk byte imports"),
                      ("alloc", "New owned setter allocations"), ("reuse", "Reused owned setter buffers"),
                      ("unchanged", "Skipped equal replacements"), ("skip_bool", "Skipped boolean writes")]:
        values = [f"{c[workload][key]:,}" for workload in ("point", "collection") for c in (m5, m6)]
        print(f"| {name} | " + " | ".join(values) + " |")


def lifetimes(directory):
    data = load(directory, 6)
    assert data["batch"]["mutation_requests"] == 2144
    reference = directory.parent / "todo-puro/m5.json"
    if reference.is_file():
        previous = json.loads(reference.read_text())
        assert previous["compiler"] == data["m5_compiler"]
        for key in ("handler", "p0", "runtime", "connections", "generators", "cycles"):
            assert previous[key] == data[key]
        for key in ("input_sha256", "response_sha256", "mutation_sha256"):
            assert previous["batch"][key] == data["batch"][key]
        for old, new in ((previous, data), (previous["batch"], data["batch"])):
            for mode, digest in old["files"].items():
                assert new["files"]["m5" if mode == "candidate" else mode] == digest
    assert any(" M6 scoped bytes " in rule for rule in data["rules"])
    assert any(" M6 scoped bytes " in rule for rule in data["batch"]["rules"])
    print("## Socket throughput\n")
    print("Median replies per second with median paired changes and 95% bootstrap intervals.\n")
    print("| Threads | M6 | M5 | OOP | P0 | Hyper | ARM64 | vs M5 | vs OOP | vs P0 |")
    print("|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
    for width in (1, 2, 4):
        rows = groups(data, width)
        values = " | ".join(f"{med(r):,.0f}" for r in rows)
        changes = " | ".join(paired(rows[0], control) for control in rows[1:4])
        print(f"| {width} | {values} | {changes} |")
    print("\n## Paired comparisons in the same rotation\n")
    print("| Threads | OOP vs P0 | M5 vs P0 | M6 vs P0 | M6 vs Hyper | M6 vs ARM64 |")
    print("|---:|---:|---:|---:|---:|---:|")
    for width in (1, 2, 4):
        rows = groups(data, width)
        pairs = [(2, 3), (1, 3), (0, 3), (0, 4), (0, 5)]
        changes = " | ".join(paired(rows[i], rows[j]) for i, j in pairs)
        print(f"| {width} | {changes} |")
    print("\n## Socket latency and resource use\n")
    print("Each cell gives median per-run p99 in milliseconds, peak RSS in MiB and server CPU in milliseconds.\n")
    print("| Threads | M6 | M5 | OOP | P0 | Hyper | ARM64 |")
    print("|---:|---:|---:|---:|---:|---:|---:|")
    for width in (1, 2, 4):
        values = " | ".join(f"{med(r, 'p99_us') / 1000:.3f} / {med(r, 'peak_rss_bytes') / 2**20:.2f} / "
                            f"{med(r, 'server_cpu_ms'):.1f}" for r in groups(data, width))
        print(f"| {width} | {values} |")
    print("\n## Collection replay\n")
    print("| Build | Median RPS | M6 vs build | Vector allocations | Requested bytes | Peak live bytes |")
    print("|---|---:|---:|---:|---:|---:|")
    rows = groups(data, 0)
    for label, group in zip(("M6", "M5", "OOP", "Flat"), rows):
        mode = group[0]["mode"]
        alloc = data["batch"]["allocations"][mode]
        delta = paired(rows[0], group) if mode != "candidate" else "—"
        print(f"| {label} | {med(group):,.0f} | {delta} | {alloc['calls']:,} | "
              f"{alloc['requested_bytes']:,} | {alloc['peak_bytes']:,} |")

    counters(directory, data)


def main(directory):
    if not __debug__:
        raise RuntimeError("Enable assertions")
    if (directory / "m6.json").exists():
        return lifetimes(directory)
    stages = [load(directory, stage) for stage in range(1, 6)]
    for data in stages:
        for key in ["p0", "handler", "runtime", "compiler", "connections", "generators", "cycles"]:
            assert data[key] == stages[0][key]
        for name, value in data["files"].items():
            if name != "candidate":
                assert stages[0]["files"][name] == value
        for key in ["input_sha256", "response_sha256"]:
            assert data["batch"][key] == stages[0]["batch"][key]
    print("## Socket throughput\n")
    print("Median replies per second. Each row uses fresh measurements of all controls.")
    print("The last two columns give median paired changes in percent with 95% bootstrap intervals.\n")
    print("| Stage | Threads | Candidate | OOP | P0 | Hyper | ARM64 | vs OOP | vs P0 |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|---:|")
    for data in stages:
        for width in (1, 2, 4):
            rows = groups(data, width)
            values = " | ".join(f"{med(r):,}" for r in rows)
            print(f"| M{data['stage']} | {width} | {values} | {paired(rows[0], rows[1])} | {paired(rows[0], rows[2])} |")
    print("\n## Collection replay\n")
    print("| Stage | Candidate RPS | OOP RPS | Flat RPS | vs OOP | vs flat | Allocations | Requested bytes | Peak live bytes |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|---:|")
    for data in stages:
        rows = groups(data, 0)
        values = " | ".join(f"{med(r):,}" for r in rows)
        alloc = data["batch"]["allocations"]["candidate"]
        print(f"| M{data['stage']} | {values} | {paired(rows[0], rows[1])} | {paired(rows[0], rows[2])} | "
              f"{alloc['calls']:,} | {alloc['requested_bytes']:,} | {alloc['peak_bytes']:,} |")
    print("\n## Socket latency and resource use\n")
    print("Each cell gives median per-run p99 in milliseconds, peak RSS in MiB and server CPU in milliseconds.\n")
    print("| Stage | Threads | " + " | ".join(NAMES) + " |")
    print("|---|---:|---:|---:|---:|---:|---:|")
    for data in stages:
        for width in (1, 2, 4):
            values = " | ".join(f"{med(r, 'p99_us') / 1000:.3f} / {med(r, 'peak_rss_bytes') / 2**20:.2f} / "
                                f"{med(r, 'server_cpu_ms'):.1f}" for r in groups(data, width))
            print(f"| M{data['stage']} | {width} | {values} |")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
