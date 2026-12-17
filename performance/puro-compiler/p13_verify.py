"""Reconcile the search, exhaustive observations and uninstrumented comparisons."""
import argparse
from itertools import combinations
from pathlib import Path

import lab
from p11_verify import paired
import p13_build as build
import p13_fault
import p13_measure as measure
import p13_native
import p13_search as search
import p13_sensitivity
from p13_build import ARMS, OUT, ROOT, REUSE, SHARE, b, bench, c, m, prev, prior, r, share


def archived_inputs():
    # The bootstrap copies io.c into its build directory. Check the original
    # source against C8 so archived measurements need no compiler artifacts.
    adapter = lab.sha(lab.HERE / "io.c")
    assert adapter == c.read(lab.HERE / "checkpoints/c8/build.json")["sources"]["io.c"]
    return dict(records=[lab.sha(path) for path in build.INPUTS], recipe=lab.sha(Path(build.__file__)),
        windows=lab.sha(build.SRC / "windows.c"), probe=lab.sha(b.alloc.PROBE),
        share=lab.sha(prev.SRC / "share.c"), guard=lab.sha(prior.SRC / "reuse.c"),
        layout=lab.sha(prev.SRC / "layout.h"), adapter=adapter, sites=lab.sha(prior.SITES))


def controls(replay):
    plan = c.read(OUT / "plan.json")
    assert plan == measure.spec() and len(plan["cases"]) == 37
    binary = c.read(OUT / "build.json")
    assert binary["inputs"] == archived_inputs() and set(binary["arms"]) == set(ARMS)
    if replay:
        assert binary["inputs"] == build.inputs()
    for field in ("ir", "driver", "windows"):
        assert len({x[field] for x in binary["arms"].values()}) == len(ARMS)
    assert not {x["driver"] for x in binary["arms"].values()} & {x["windows"] for x in binary["arms"].values()}
    for mask, info in build.records().items():
        row = binary["arms"][ARMS[mask]]
        assert row["driver"] == info["binary"] and row["ir"] == info["ir"]
    checks = c.read(OUT / "checks.json")
    corpus = c.read(b.OUT / "checks.json")["corpus"]
    assert checks["arms"] == list(ARMS) and checks["build"] == plan["build"]
    assert checks["expected"] == corpus["expected"] and len(checks["expected"]) == 109
    assert checks["inventory"] == corpus["inventory"] == lab.sha(lab.HERE / "checkpoints/c7/inventory.json")
    assert sum(x[0] == 0 for x in checks["expected"].values()) == 101
    sel = c.read(OUT / "selector.json")
    assert sel["source"] == lab.sha(search.SOURCE) and sel["recipe"] == lab.sha(Path(search.__file__))
    assert sel["host"] == binary["arms"][ARMS[7]]["driver"]
    examples = list(search.trials())
    exact = [obj.exhaustive() for obj in examples]
    stats = sel["modes"]["optimize"]["checks"]
    assert stats == sel["modes"]["off"]["checks"] and stats["menus"] == len(examples)
    assert stats["exact_digest"] == lab.digest(str(exact).encode())
    if replay:
        for mode, exe in (("off", ROOT / "search-off"), ("optimize", search.EXE)):
            assert lab.sha(exe) == sel["modes"][mode]["exe"]
            assert search.exercise(exe) == stats
    print("Validated eight builds,", len(examples), "synthetic menus, 109 corpus outputs per build")
    return plan


def read_profiles(plan, replay):
    singles = c.read(OUT / "singles.json")
    choices = c.read(OUT / "choices.json")
    assert choices["plan"] == lab.sha(OUT / "plan.json") and choices["singles"] == lab.sha(OUT / "singles.json")
    assert choices["batch_elapsed_ns"] > 0
    selections = choices["decisions"]
    if replay:
        assert measure.select(singles)[0] == selections
    joint = c.read(OUT / "joint.json")
    assert joint["choices"] == lab.sha(OUT / "choices.json")
    assert singles.keys() == joint["cases"].keys() == plan["cases"].keys()
    assert set(selections) == {k for k in singles if k.endswith("/emit-llvm")} and len(selections) == 13
    p10 = c.read(prev.OUT / "allocations.json")
    p11 = c.read(prior.OUT / "allocations.json")
    refs = {0: c.read(r.OUT / "allocations.json"), 1: c.read(share.cold.DEST / "allocations.json"),
            2: p10["shared"], 3: p10["both"], 5: p11["p9_reuse"], 7: p11["p10_reuse"]}
    tables, rows = {}, []
    for key, base in singles.items():
        other = joint["cases"][key]
        assert set(base) == set(plan["features"]) and set(other) == set(plan["evaluation"])
        cells = {**base, **other}
        tables[key] = [cells[name] for name in ARMS]
        model = search.menu(base)
        for mask, row in enumerate(tables[key]):
            assert row["output"] == plan["cases"][key] and row["final"] == 0
            assert row["visits"] == [int(key in selections)]*4
            assert len(row["phases"]) == 5 and min(row["phases"]) >= 0
            assert max(row["phases"]) == row["peak"] > 0 and row["requested"] >= row["peak"]
            if mask in refs:
                assert all(row[field] == refs[mask][key][field]
                           for field in ("count", "requested", "peak", "final", "output"))
            # Separately validate the action and disposal counts at both guarded sites.
            physical = refs[2][key]
            assert row["physical"] == ([physical["seen"], physical["matched"]] if mask & SHARE else [])
            assert row["decisions"] == (refs[5][key]["decisions"] if mask & REUSE else "")
            for field in ("count", "requested"):
                assert row[field] == refs[5 if mask & REUSE else 0][key][field]
            expected = model.project(mask)
            actual = row["phases"]
            largest = measure.PHASES[actual.index(max(actual))]
            rows.append(dict(case=key, arm=ARMS[mask], peak=row["peak"], predicted=max(expected),
                error_bytes=max(expected)-row["peak"], dominant=largest, count=row["count"],
                requested=row["requested"], **dict(zip(measure.PHASES, actual)),
                **{"predicted_" + n: v for n, v in zip(measure.PHASES, expected)}))
    m.write_csv(OUT / "profiles.csv", rows)
    combined = [row for row in rows if row["case"] in selections and row["arm"] in plan["evaluation"]]
    print("Validated", len(rows), "profiles including", len(combined), "joint emission cells")
    print("Maximum absolute prediction error in bytes", max(abs(row["error_bytes"]) for row in combined),
          "whole run,", max(abs(row[name] - row["predicted_" + name]) for row in combined
                             for name in measure.PHASES), "per phase")
    return singles, selections, tables


def hindsight_greedy(model, peaks):
    # This additional comparator gets measured peaks even for combinations.
    mask = 0
    while True:
        candidates = [mask] + [mask | bit for bit in (1, 2, 4)]
        best = min((m for m in candidates if model.legal(m)), key=lambda m: search.rank(m, peaks[m]))
        if mask == best:
            return mask
        mask = best


def assess(singles, selections, tables):
    rows = []
    for key, budgets in selections.items():
        peaks = [row["peak"] for row in tables[key]]
        assert set(budgets) == {"1", "2", "3"}
        for k, item in budgets.items():
            obj = search.menu(singles[key], budget=int(k))
            scalar = search.menu(singles[key], collapse=True, budget=int(k))
            assert item["scalar"] == scalar.greedy() and item["greedy"] == obj.greedy()
            assert item["exhaustive_model"] == obj.exhaustive()
            assert 0 < item["visits"] <= search.LIMIT
            assert not item["limited"] or item["visits"] == search.LIMIT
            picked = item["mask"]
            assert obj.legal(picked) and max(obj.project(picked)) == item["predicted"]
            assert item["limited"] or picked == obj.exhaustive()
            optimum = min((x for x in range(8) if obj.legal(x)), key=lambda x: search.rank(x, peaks[x]))
            result = dict(case=key, budget=k, visits=item["visits"], limited=int(item["limited"]),
                          best=ARMS[optimum], best_peak=peaks[optimum], predicted=item["predicted"])
            for name, mask in (("scalar", item["scalar"]), ("greedy", item["greedy"]),
                               ("bounded", picked), ("model", item["exhaustive_model"]),
                               ("measured_greedy", hindsight_greedy(obj, peaks))):
                assert obj.legal(mask) and peaks[mask] >= peaks[optimum]
                result[name] = ARMS[mask]
                result[name + "_peak"] = peaks[mask]
                result[name + "_gap_pct"] = round(100*(peaks[mask]/peaks[optimum]-1), 6)
            rows.append(result)
    m.write_csv(OUT / "selection.csv", rows)
    for k in ("1", "2", "3"):
        subset = [x for x in rows if x["budget"] == k]
        print("Budget", k, "optimal peaks", {name: sum(x[name+"_peak"] == x["best_peak"] for x in subset)
            for name in ("scalar", "greedy", "bounded", "model", "measured_greedy")})


def timing(plan, selections):
    pairs = []
    comparisons = []
    for key, selection in selections.items():
        records = c.read(OUT / "pairs" / (key.replace("/", "-") + ".json"))
        orders = measure.orders(key, selection)
        assert len(records) == len(orders) == plan["rounds"] + 1
        for obs, order in zip(records, orders):
            assert obs["output"] == plan["cases"][key] and obs["order"] == order
            assert set(obs["metrics"]) == set(order) and len(order) == len(set(order))
            assert all(len(x) == 4 and min(x) >= 0 and min(x[:2]) > 0 for x in obs["metrics"].values())
        for base, target in combinations(orders[0], 2):
            assert sum(x.index(base) < x.index(target) for x in orders[1:]) == plan["rounds"] // 2
            row = dict(case=key, baseline=base, candidate=target)
            for column, name, scale in [(1, "MiB", 2**20), (0, "ms", 1e6)]:
                stats = paired(records[1:], base, target, column, scale)
                row.update({name + "_" + k: v for k, v in stats.items()})
            if key == bench.FULL:
                print(base, target, row["MiB_ratio"], row["MiB_result"], row["ms_ratio"], row["ms_result"])
            pairs.append(row)
        # Check the frozen decision against each simpler alternative. The
        # clock and RSS observations cannot change which build was chosen.
        for budget, item in selection.items():
            candidate = ARMS[item["mask"]]
            for method, mask in (("base", 0), ("scalar", item["scalar"]), ("greedy", item["greedy"])):
                baseline = ARMS[mask]
                if candidate == baseline or candidate not in orders[0] or baseline not in orders[0]:
                    continue
                row = dict(case=key, budget=budget, method=method, baseline=baseline, candidate=candidate)
                for column, name, scale in [(1, "MiB", 2**20), (0, "ms", 1e6)]:
                    stats = paired(records[1:], baseline, candidate, column, scale)
                    row.update({name + "_" + k: v for k, v in stats.items()})
                row["both_upper_at_most_one"] = int(max(row["ms_high"], row["MiB_high"]) <= 1)
                comparisons.append(row)
    m.write_csv(OUT / "summary.csv", pairs)
    m.write_csv(OUT / "comparisons.csv", comparisons)


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Enable Python assertions before verifying P13")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--replay", action="store_true", help="rerun the recorded Clust selectors")
    args = parser.parse_args()
    protocol = controls(args.replay)
    profiles, decisions, observed = read_profiles(protocol, args.replay)
    assess(profiles, decisions, observed)
    p13_sensitivity.verify(args.replay)
    timing(protocol, decisions)
    p13_native.verify()
    p13_fault.verify()
