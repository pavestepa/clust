"""Verify the stored P11 experiments without recompiling or running the compiler."""
import csv
from itertools import combinations
from pathlib import Path
from statistics import median, quantiles

from c9_summary import interval
import lab
from p10_verify import GRAPH_FIELDS, VOLUME_FIELDS, WIDTH
import p11_build as build
import p11_fault
import p11_measure as mm
import p11_native
import p11_peak
import p11_scan
from p11_scan import OUT, PINNED, SITES, SRC, b, bench, c, m, prev, share


def scan():
    data = c.read(OUT / "scan.json")
    assert data["parent"] == PINNED["p9"] and data["sites"] == lab.sha(SITES)
    assert data["layout"] == lab.sha(prev.SRC / "layout.h")
    assert data["counter"] == lab.sha(SRC / "scan.c") and data["fields"] == lab.sha(prev.SRC / "scan.c")
    assert data["recipe"] == lab.sha(Path(p11_scan.__file__))
    cases = data["cases"]
    tasks = mm.spec()["tasks"]
    assert tasks.keys() == cases.keys() and len(tasks) == 13
    summary, fields, graphs = [], [], []
    for key, case in cases.items():
        assert case["output"] == tasks[key]
        first, second, *lines = case["lines"]
        tag, *counts = first.split()
        assert tag == "A" and len(counts) == 3
        counts = list(map(int, counts))
        tag, flag, functions = second.split()
        n, separate = int(functions), int(flag)
        assert tag == "P" and n == sum(counts) > 0 and min(counts) >= 0
        assert separate == int(counts[1] + counts[2] > 0)
        pairs, modes, attrs, vectors = [], [], {}, {}
        for line in lines:
            tag, *args = line.split()
            if tag == "G":
                nums = list(map(int, args))
                assert len(nums) == len(GRAPH_FIELDS) and min(nums) >= 0
                row = dict(zip(GRAPH_FIELDS, nums))
                assert row["id"] == len(pairs) and set(nums[1:4]) <= {0, 1}
                assert row["changed_pairs"] <= min(row["checked_blocks"], row["physical_blocks"])
                if row["same"]:
                    assert row["blocks_equal"] and row["locals_equal"] and not row["changed_pairs"]
                    for group in ("blocks", "locals"):
                        assert row["checked_" + group] == row["physical_" + group]
                # P10 called the second argument physical. P11 observes the earlier plan input.
                pairs.append({k.replace("physical_", "planning_"): v for k, v in row.items()})
            elif tag == "R":
                index, mode = map(int, args)
                assert index == len(modes) and mode in (0, 1, 2)
                modes.append(mode)
            elif tag == "F":
                name, compared, diff = args
                compared, diff = int(compared), int(diff)
                assert separate and name not in attrs and 0 <= diff <= compared
                attrs[name] = (compared, diff)
                fields.append(dict(case=key, field=name, compared=compared, different=diff))
            else:
                assert tag == "V"
                side, kind, *raw = args
                side = int(side)
                nums = list(map(int, raw))
                assert kind in WIDTH and 0 <= side <= separate and (side, kind) not in vectors
                assert len(nums) == len(VOLUME_FIELDS) and min(nums) >= 0
                vec = dict(zip(VOLUME_FIELDS, nums))
                assert vec["length"] <= vec["capacity"] and vec["vectors"] == sum(nums[5:])
                assert vec["reserved"] == vec["capacity"] * WIDTH[kind]
                assert vec["used"] == vec["length"] * WIDTH[kind]
                vectors[side, kind] = vec
        assert len(pairs) == len(modes) == n * separate
        assert len(vectors) == len(WIDTH) * (1 + separate)
        assert all(vectors[i, "graphs"]["length"] == n for i in range(1 + separate))
        if separate:
            assert [modes.count(i) for i in range(3)] == counts
            assert attrs["graph.result_access"] == attrs["graph.all"] == (n, n - counts[0])
            assert attrs["block.all"] == (sum(min(x["planning_blocks"], x["checked_blocks"]) for x in pairs),
                                          sum(x["changed_pairs"] for x in pairs))
            for group in ("blocks", "locals"):
                assert attrs["graph." + group] == (n, n - sum(x[group + "_equal"] for x in pairs))
                assert sum(x["planning_" + group] for x in pairs) == vectors[1, group]["length"]
            trees = sum(vectors[1, kind]["reserved"] for kind in ("blocks", "locals", "args", "children", "ends"))
            assert trees == sum(x["block_bytes"] + x["local_bytes"] for x in pairs)
        for mode, row in zip(modes, pairs):
            assert row["same"] == int(mode == 0)
            graphs.append(dict(case=key, access=mode, **row))
        summary.append(dict(case=key, functions=n, compared=len(pairs), already_reused=n-len(pairs),
            skipped=modes.count(0), readonly=modes.count(1), mutable=modes.count(2),
            equal_tree_bytes=sum(x["block_bytes"] + x["local_bytes"] for x in pairs if x["same"]),
            planning_reserved=sum(v["reserved"] for (side, _), v in vectors.items() if side)))
    for name, rows in (("cases", summary), ("fields", fields), ("graphs", graphs)):
        m.write_csv(OUT / (name + ".csv"), rows)
    compare_boundaries(graphs)
    print("Planning inputs compared", len(graphs), "equal", sum(x["same"] for x in graphs))
    return cases


def compare_boundaries(graphs):
    """Keep concrete counterexamples to using the planning rule at the ABI boundary."""
    with (prev.OUT / "graphs.csv").open(newline="") as stream:
        physical = {(x["case"], int(x["id"])): x for x in csv.DictReader(stream)}
    assert len(physical) == len(graphs)
    differences = []
    for row in graphs:
        other = physical.pop((row["case"], row["id"]))
        assert all(row[k] == int(other[k]) for k in ("checked_blocks", "checked_locals"))
        if row["same"] == int(other["same"]):
            continue
        assert row["same"] and row["access"] == 0
        assert all(int(other["physical_" + k]) > row["planning_" + k] for k in ("blocks", "locals"))
        differences.append(dict(case=row["case"], id=row["id"], planned_blocks=row["planning_blocks"],
            physical_blocks=int(other["physical_blocks"]), planned_locals=row["planning_locals"],
            physical_locals=int(other["physical_locals"])))
    assert not physical
    assert [(x["case"], x["id"]) for x in differences] == [(bench.FULL, 723), (bench.FULL, 724)]
    m.write_csv(OUT / "planning-only.csv", differences)


def claims(cases):
    info = c.read(OUT / "build.json")
    assert info["parents"] == PINNED and info["inputs"] == build.inputs()
    assert info["variants"]["p9"]["base"] == c.read(share.cold.DEST / "build.json")["binary"]
    assert info["variants"]["p10"]["base"] == c.read(prev.OUT / "build.json")["variants"]["cold"]["binary"]
    assert len({v[k] for v in info["variants"].values() for k in ("base", "binary")}) == 4
    expected = c.read(b.OUT / "checks.json")["corpus"]
    checks = c.read(OUT / "checks.json")
    assert checks["arms"] == [x for _, x in mm.COMPARISONS] and checks["build"] == lab.sha(OUT / "build.json")
    assert checks["inventory"] == expected["inventory"] == lab.sha(lab.HERE / "checkpoints/c7/inventory.json")
    assert expected["expected"] == checks["expected"] and len(checks["expected"]) == 109
    assert sum(x[0] == 0 for x in checks["expected"].values()) == 101
    totals = c.read(OUT / "allocations.json")
    refs = mm.controls()
    traffic = []
    for parent, arm in mm.COMPARISONS:
        baseline = refs[parent]
        assert baseline.keys() == totals[arm].keys() and len(baseline) == 37
        for key, ref in baseline.items():
            row = totals[arm][key]
            assert row["output"] == ref["output"] and row["final"] == ref["final"] == 0
            assert row["decisions"] == mm.admissions(key, cases)
            assert row["physical"] == (f'P10 {ref["seen"]} {ref["matched"]}' if parent == "p10" else "")
            assert 0 < row["peak"] <= ref["peak"] and row["peak"] <= row["requested"]
            assert "1" in row["decisions"] or row["peak"] == ref["peak"]
            result = dict(case=key, baseline=parent, candidate=arm, skipped=row["decisions"].count("1"),
                          rebuilt=row["decisions"].count("0"))
            for metric in ("count", "requested", "peak"):
                saved = ref[metric] - row[metric]
                if metric != "peak":
                    assert (saved > 0 if result["skipped"] else saved == 0)
                    assert row[metric] == totals["p9_reuse"][key][metric]
                result.update({metric + "_base": ref[metric], metric + "_candidate": row[metric],
                               metric + "_saved": saved})
            traffic.append(result)
            if key == bench.FULL:
                print(result)
    m.write_csv(OUT / "traffic.csv", traffic)
    print("Verified 109 corpus outputs and 37 allocation probes per variant")


def paired(records, base, candidate, column, unit):
    values = {}
    series = []
    for arm, name in ((base, "base"), (candidate, "candidate")):
        seq = [obs["metrics"][arm][column] / unit for obs in records]
        low, center, high = quantiles(seq, n=4, method="inclusive")
        values.update({name: round(center, 6), name + "_q1": round(low, 6), name + "_q3": round(high, 6)})
        series.append(seq)
    ratios = [y / x for x, y in zip(*series)]
    center, low, high = interval(series[1], series[0])
    sensitivity = [median(subset) for subset in combinations(ratios, len(ratios)-2)]
    values.update(ratio=round(center, 7), low=round(low, 7), high=round(high, 7),
        lower_pairs=sum(x < 1 for x in ratios), omit_two_min=round(min(sensitivity), 7),
        omit_two_max=round(max(sensitivity), 7),
        result="improved" if high < 1 else "regressed" if low > 1 else "inconclusive")
    return values


def timings():
    plan = c.read(OUT / "plan.json")
    assert plan == mm.spec() and plan["rounds"] == 10
    rows = []
    for key, digest in plan["tasks"].items():
        records = c.read(OUT / "pairs" / (key.replace("/", "-") + ".json"))
        assert len(records) == 11
        for obs, order in zip(records, [plan["warmup"], *plan["orders"]]):
            assert obs["output"] == digest and obs["order"] == order and set(obs["metrics"]) == set(mm.BINS)
            assert all(len(x) == 4 and min(x) >= 0 and x[0] > 0 and x[1] > 0 for x in obs["metrics"].values())
        for base, candidate in (*mm.COMPARISONS, ("p9", "p10_reuse")):
            assert sum(x.index(base) < x.index(candidate) for x in plan["orders"]) == 5
            row = dict(case=key, baseline=base, candidate=candidate)
            for column, name, unit in [(1, "MiB", 2**20), (0, "ms", 1e6)]:
                stats = paired(records[1:], base, candidate, column, unit)
                row.update({name + "_" + k: v for k, v in stats.items()})
            rows.append(row)
            if key == bench.FULL:
                print(base, candidate, *(row[k] for k in ("MiB_ratio", "MiB_result", "ms_ratio", "ms_result")))
    m.write_csv(OUT / "summary.csv", rows)


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("The verifier requires Python assertions")
    claims(scan())
    timings()
    p11_fault.verify()
    p11_native.verify()
    p11_peak.verify()
