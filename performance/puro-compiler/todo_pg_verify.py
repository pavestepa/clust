"""Verify the frozen sample order and recompute summaries from individual measurements."""
import argparse
import csv
import gzip
import json
import math
from statistics import median

from todo_pg_bench import ab, BIN, c, lab, MODES, order, OUT, WORK
from todo_pg_compile import ARMS, EMIT, FIELDS, STRESS, stress_order


def archive_payload(data):
    assert data.startswith(b"!<arch>\n")
    pos = 8
    while pos < len(data):
        header = data[pos:pos+60]
        assert header[-2:] == b"\x60\n"
        length = int(header[48:58])
        data[pos+16:pos+28] = b" " * 12
        pos += 60 + length + length % 2
    assert pos == len(data)
    return data


def artifacts(check_files):
    receipt = c.read(OUT / "artifacts.json")
    records = receipt["artifacts"]
    assert records["fixed"].keys() == records["p14"].keys()
    different = [k for k in records["fixed"] if records["fixed"][k] != records["p14"][k]]
    assert sorted(different) == sorted(receipt["differences"])
    assert all(name.endswith("/libcodecs.a") for name in different)
    if check_files:
        for plan, files in records.items():
            for name, saved in files.items():
                path = BIN / plan / name
                assert lab.sha(path) == saved["sha256"] and path.stat().st_size == saved["bytes"]
        for name in different:
            a, b = [archive_payload(bytearray((BIN / label / name).read_bytes())) for label in records]
            assert a == b


def check_trace(series, i, row):
    raw = gzip.decompress((WORK / "traces" / series / f"{i:03d}.json.gz").read_bytes())
    assert lab.digest(raw) == row["trace_sha256"]
    result = json.loads(raw)
    if series in ("concurrent", "stress"):
        metrics = ab.summarize(result, row["connections"], 4096 if series == "concurrent" else 32768)
        assert all(row[field] == value for field, value in metrics.items())
    else:
        values = sorted(result)
        assert len(values) == row["requests"] and values[0] > 0
        for p in (50, 95, 99):
            assert row[f"p{p}_us"] == values[math.ceil(p * len(values) / 100) - 1] / 1000


def runtime(series, raw):
    data = c.read(OUT / (series + ".json"))
    config = data["config"]
    if series == "sequential":
        modes, levels, rounds, requests = ARMS, (1,), 12, 10414
        assert config["async_smoke_requests"] == dict.fromkeys(ARMS, 128 * 7)
    else:
        if series == "concurrent":
            modes, levels, rounds, cycles = MODES, ab.LEVELS, 8, 4096
            assert config["artifacts"] == lab.sha(OUT / "artifacts.json")
        else:
            assert series == "stress"
            modes, levels, rounds, cycles = STRESS, (1024,), 10, 32768
            assert config["compilation"] == lab.sha(OUT / "compilation.json")
        assert (config["cycles"], config["pool"], config["warmup"]) == (cycles, 16, 1)
        assert config["operations"] == list(ab.STEPS)
        assert config["levels"] == list(levels) and config["modes"] == list(modes)
        requests = cycles * 7
    assert config["rounds"] == rounds
    assert all(config["pg"][k] == "on" for k in ("fsync", "synchronous_commit", "full_page_writes"))
    i = 0
    for r in range(1, rounds + 1):
        for count in levels:
            labels = stress_order(r) if series == "stress" else order(modes, r)
            for pos, name in enumerate(labels, 1):
                row = data["samples"][i]
                assert (row["round"], row["position"], row["variant"], row.get("connections", 1)) == (
                    r, pos, name, count)
                assert row["requests"] == requests
                assert 0 < row["p50_us"] <= row["p95_us"] <= row["p99_us"] <= row["elapsed_ms"] * 1000
                assert abs(row["requests"] * 1000 / row["elapsed_ms"] - row["requests_per_second"]) < 1
                assert row["peak_rss_bytes"] > 0 and row["server_cpu_ms"] > 0
                if raw:
                    check_trace(series, i, row)
                i += 1
    assert i == len(data["samples"])
    print(series, i, "samples,", sum(s["requests"] for s in data["samples"]), "requests")
    for count in levels:
        for name in modes:
            rows = [s for s in data["samples"] if s["variant"] == name and s.get("connections", 1) == count]
            yield dict(series=series, clients=count, variant=name, n=len(rows),
                       rps=round(median(s["requests_per_second"] for s in rows), 2),
                       p50_ms=round(median(s["p50_us"] for s in rows) / 1000, 5),
                       p99_ms=round(median(s["p99_us"] for s in rows) / 1000, 5),
                       rss_mib=round(median(s["peak_rss_bytes"] for s in rows) / 2**20, 3),
                       cpu_ms=round(median(s["server_cpu_ms"] for s in rows), 3))


def compilation(raw):
    data = c.read(OUT / "compilation.json")
    config = data["config"]
    rows = data["samples"]
    assert config["fixed"] == {"1": 1, "2": 3, "3": 7}
    i = 0
    for action, labels, rounds in (("emit", EMIT, 16), ("build", ARMS, 12)):
        for kind in ("async", "sequential"):
            phases = config["diagnostics"][kind]
            verified = {}
            totals = {name: [] for name in labels}
            for r in range(1, rounds + 1):
                for pos, name in enumerate(order(labels, r), 1):
                    sample = rows[i]
                    assert [sample[k] for k in ("action", "kind", "round", "position", "variant")] == [
                        action, kind, r, pos, name]
                    assert all(sample[f] > 0 for f in FIELDS[:2])
                    if action == "emit" and name != "native-coli":
                        assert all(rec["sha256"] == sample["sha256"] and rec["peak"] == max(rec["phases"])
                                   for rec in phases.values())
                    if action == "build":
                        for key in FIELDS:
                            aggregate = max if key == "peak_rss_bytes" else sum
                            assert sample[key] == aggregate(step[key] for step in sample["phases"].values())
                        if raw and r == 1:
                            assert lab.sha(BIN / kind / name) == sample["sha256"]
                    label = "native-puro" if name in ("p14", "pair") else name
                    assert verified.setdefault(label, sample["sha256"]) == sample["sha256"]
                    totals[name].append(sample)
                    i += 1
            assert verified["native-puro"] != verified["native-coli"]
            for name, group in totals.items():
                yield dict(action=action, kind=kind, variant=name, n=len(group),
                           wall_ms=round(median(s["wall_ns"] for s in group) / 1e6, 3),
                           rss_mib=round(median(s["peak_rss_bytes"] for s in group) / 2**20, 3),
                           cpu_ms=round(median(s["user_ns"] + s["system_ns"] for s in group) / 1e6, 3),
                           bytes=group[0]["bytes"], sha256=group[0]["sha256"])
    assert i == len(rows) == 400
    print(i, "compiler samples")


def comparisons():
    from c9_summary import interval

    def paired(rows, label, pairs, fields):
        for left, right in pairs:
            for field in fields:
                def values(name):
                    return [s[field] for s in rows if s["variant"] == name]
                a, b = values(left), values(right)
                mid, low, high = interval(a, b)
                yield dict(series=label, candidate=left, reference=right, metric=field, rounds=len(a),
                           paired_pct=round((mid - 1) * 100, 3), low_pct=round((low - 1) * 100, 3),
                           high_pct=round((high - 1) * 100, 3))

    for series in ("stress", "sequential"):
        pairs = [("native-puro", name) for name in ("hyper", "native-coli", "arm64")]
        pairs.append(("p14", "native-puro"))
        yield from paired(c.read(OUT / (series + ".json"))["samples"], series, pairs,
                          ("requests_per_second", "peak_rss_bytes", "p99_us", "server_cpu_ms"))
    builds = c.read(OUT / "compilation.json")["samples"]
    for kind in ("async", "sequential"):
        for action in ("emit", "build"):
            rows = [s for s in builds if s["kind"] == kind and s["action"] == action]
            pairs = [("p14", "native-puro"), ("p14", "pair"), ("native-puro", "native-coli")]
            if action == "emit":
                pairs.extend([("p14", "direct"), ("native-puro", "rust-host")])
            else:
                pairs.extend([("native-puro", "hyper"), ("native-puro", "arm64")])
            yield from paired(rows, kind + "-" + action, pairs, ("wall_ns", "peak_rss_bytes"))


def save(name, rows):
    with (OUT / name).open("w", newline="") as stream:
        writer = csv.DictWriter(stream, fieldnames=list(rows[0]), lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--raw", action="store_true", help="also check local binaries and every latency trace")
    parser.add_argument("--csv", action="store_true", help="write the median tables")
    args = parser.parse_args()
    assert __debug__
    artifacts(args.raw)
    comp = list(compilation(args.raw))
    runs = [row for name in ("concurrent", "sequential", "stress") for row in runtime(name, args.raw)]
    ratios = list(comparisons())
    if args.csv:
        save("compilation.csv", comp)
        save("runtime.csv", runs)
        save("paired.csv", ratios)


if __name__ == "__main__":
    main()
