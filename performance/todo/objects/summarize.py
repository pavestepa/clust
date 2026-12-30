"""Check saved rotations, then print medians and paired throughput differences."""
import json
from pathlib import Path
import random
from statistics import median
import sys


def paired(a, b):
    # Resample whole pairs to preserve round-to-round correlation.
    deltas = [100 * (x["rps"] / y["rps"] - 1) for x, y in zip(a, b)]
    rng = random.Random(29)
    draws = sorted(median(rng.choices(deltas, k=len(deltas))) for _ in range(10000))
    return f"{median(deltas):+.2f}% [{draws[249]:+.2f}, {draws[9749]:+.2f}]"


def table(groups, rounds):
    print("Mode | RPS | p99 ms | RSS MiB | CPU ms | Objects vs mode, paired 95% interval")
    for mode, rows in groups.items():
        assert [r["round"] for r in rows] == list(range(1, rounds + 1))
        rps = median(r["rps"] for r in rows)
        rss = median(r["peak_rss_bytes"] for r in rows) / 2**20
        p99 = median(r.get("p99_us", 0) for r in rows) / 1000
        cpu = median(r.get("server_cpu_ms", 0) for r in rows)
        delta = paired(groups["objects"], rows) if mode != "objects" else "-"
        print(f"{mode} | {rps:,.1f} | {round(p99, 3) or '-'} | {rss:.2f} | {round(cpu, 3) or '-'} | {delta}")


def main(directory):
    network = json.loads((directory / "sockets.json").read_text())
    rows = network["samples"]
    assert len(rows) == 12 * network["rounds"]
    for row in rows:
        assert row["requests"] == network["cycles"] * 7
        assert row["rps"] == round(row["requests"] * 1e9 / row["elapsed_ns"])
        assert 0 < row["p50_us"] <= row["p95_us"] <= row["p99_us"]
    for width in (1, 2, 4):
        groups = {m: [r for r in rows if r["threads"] == width and r["mode"] == m]
                  for m in ("objects", "clust", "hyper", "arm64")}
        for samples in groups.values():
            assert sorted(r["position"] for r in samples) == list(range(12))
        print("Server threads", width)
        table(groups, network["rounds"])

    batch = json.loads((directory / "batch.json").read_text())
    rows = batch["samples"]
    for row in rows:
        assert row["rps"] == round(batch["requests"] * 1000 / row["elapsed_ms"])
    print("Batch")
    table({m: [r for r in rows if r["mode"] == m] for m in batch["binaries"]},
          8 * len(batch["binaries"]))
    for mode, stats in batch["allocations"].items():
        assert stats["live_bytes"] == 0
        builds = [r for r in batch["build"] if r["mode"] == mode]
        assert len(builds) == 8
        print(mode, stats, median(r["build_ms"] for r in builds),
              median(r["peak_bytes"] for r in builds) / 2**20)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Enable assertions")
    main(Path(sys.argv[1]))
