"""Reconstruct P14 rankings, paired statistics and build limits from frozen results."""
import argparse
from fractions import Fraction
from itertools import combinations
from pathlib import Path
from statistics import median, quantiles

import lab
from p11_verify import paired
import p14_measure as measure
import p14_plan as plan
import p14_stress as stress
import p14_tokens as tokens
from p14_plan import ARMS, BUILD, EMIT, LAUNCH, OUT, ROOT, b, c, cases, driver, fit, old, search

EMPTY = lab.digest(b"")
POLICIES = ("bounded", "fixed", "pooled", "greedy", "mean", "scalar", "same_input")


def controls(replay):
    saved = c.read(OUT / "model.json")
    model = saved["model"]
    assert model == fit.fit(model["train"]) and len(model["train"]) == 9
    assert saved["generated"] == lab.digest(fit.render(model).encode())
    assert saved["modes"]["off"]["masks"] == saved["modes"]["optimize"]["masks"]
    plan_file = OUT / "plan.json"
    frozen = c.read(plan_file)
    assert frozen["plan"] == plan.procedure()
    decisions = c.read(OUT / "choices.json")
    assert decisions["plan"] == lab.sha(plan_file)
    if replay:
        plan.check()
        assert fit.collect() == model["train"]
        assert frozen["tools"] == plan.tools()
    tasks = frozen["plan"]["tasks"]
    assert plan.predictions(model, tasks, replay) == decisions["decisions"]
    rows = c.read(OUT / "diagnostics.json")
    assert rows["inputs"] == measure.inputs() and rows["cases"].keys() == tasks.keys()
    for key, row in rows["cases"].items():
        ref = row["expected"]
        assert ref == row["rust_host"] and ref[0] == 0 and ref[2] == EMPTY
        assert set(row["cells"]) == set(ARMS)
        assert set(row["explain"]) == {"off", "analyze", "optimize"}
        assert row["explain"]["optimize"]["output"][:2] == ref[:2]
        for mode, trace in row["explain"].items():
            assert trace["output"][0] == 0 and (trace["lines"] == 0) == (mode == "off")
        for i, name in enumerate(ARMS):
            cell = row["cells"][name]
            assert cell["output"] == ref[1] and cell["final"] == 0 and cell["diagnostic_ns"] > 0
            assert cell["visits"] == [1]*4 and len(cell["phases"]) == 5
            assert 0 < max(cell["phases"]) == cell["peak"] <= cell["requested"]
            assert cell["physical"] == (row["cells"]["p10"]["physical"] if i & old.SHARE else [])
            assert cell["decisions"] == (row["cells"]["p11"]["decisions"] if i & old.REUSE else "")
    return frozen, decisions["decisions"], rows["cases"]


def leave_one_out(replay):
    # This sensitivity analysis never changes the table shipped to the held-out runs.
    rows = c.read(OUT / "model.json")["model"]["train"]
    single = c.read(old.OUT / "singles.json")
    joint = c.read(old.OUT / "joint.json")["cases"]
    batch, result = [], []
    for key, info in rows.items():
        others = [k for k, row in rows.items() if k != key and row["bucket"] == info["bucket"]]
        assert len(others) >= 3
        def normalized(arm, j):
            return round(fit.SCALE * median(Fraction(single[k][arm]["phases"][j],
                                                     single[k]["base"]["peak"]) for k in others))
        vectors = {ARMS[i]: dict(phases=[normalized(ARMS[i], j) for j in range(5)]) for i in search.SINGLES}
        observed = {**single[key], **joint[key]}
        for k in (1, 2, 3):
            obj = search.menu(vectors, budget=k)
            batch.append((obj, search.LIMIT))
            selected = ARMS[obj.exhaustive()]
            best = min((m for m in range(8) if obj.legal(m)),
                       key=lambda m: search.rank(m, observed[ARMS[m]]["peak"]))
            value, minimum = observed[selected]["peak"], observed[ARMS[best]]["peak"]
            result.append(dict(held_out=key, budget=k, bucket=info["bucket"], other_count=len(others),
                          model=selected, best=ARMS[best], peak=value, minimum=minimum,
                          gap_pct=round(100*(value/minimum-1), 6)))
    if replay:
        actual, _ = search.run(batch)
        assert [x["model"] for x in result] == [ARMS[row["mask"]] for row in actual]
    old.m.write_csv(OUT / "leave-one-out.csv", result)
    print("Omission tests with a gap", [row for row in result if row["peak"] != row["minimum"]])


def ranking(frozen, choices, profiles):
    decisions, ranks = [], []
    for key, row in profiles.items():
        task = frozen["plan"]["tasks"][key]
        cells = row["cells"]
        peaks = [cells[label]["peak"] for label in ARMS]
        singles = {ARMS[i]: cells[ARMS[i]] for i in search.SINGLES}
        for k, item in choices[key].items():
            local = search.menu(singles, budget=int(k))
            legal = [m for m in range(8) if local.legal(m)]
            optimum = min(legal, key=lambda m: search.rank(m, peaks[m]))
            scores = {int(i): v for i, v in item["scores"].items()}
            assert set(scores) == set(legal)
            record = dict(case=key, budget=k, bucket=task["bucket"], best=ARMS[optimum],
                          best_peak=peaks[optimum], base_peak=peaks[0])
            counts = dict(concordant=0, reversed=0, tied_prediction=0, tied_measurement=0)
            for i, j in combinations(legal, 2):
                sign = (scores[i]-scores[j]) * (peaks[i]-peaks[j])
                if peaks[i] == peaks[j]:
                    counts["tied_measurement"] += 1
                elif not sign:
                    counts["tied_prediction"] += 1
                else:
                    counts["concordant" if sign > 0 else "reversed"] += 1
            record.update(counts)
            for m in legal:
                ranks.append(dict(case=key, budget=k, arm=ARMS[m], score=scores[m],
                    measured=peaks[m], measured_ppm=round(fit.SCALE * peaks[m] / peaks[0]),
                    same_input_peak=local.score(m)[0], diagnostic_ns=cells[ARMS[m]]["diagnostic_ns"]))
            for label in POLICIES:
                mask = local.exhaustive() if label == "same_input" else item[label]
                assert mask in legal
                record[label] = ARMS[mask]
                record[label + "_peak"] = peaks[mask]
                record[label + "_gap_pct"] = round(100*(peaks[mask]/peaks[optimum]-1), 6)
            decisions.append(record)
    old.m.write_csv(OUT / "selection.csv", decisions)
    old.m.write_csv(OUT / "ranking.csv", ranks)
    for k in ("1", "2", "3"):
        subset = [r for r in decisions if r["budget"] == k and r["case"].endswith("-clean")]
        print("Optimal clean peaks with", k, "rules", {x: sum(r[x+"_peak"] == r["best_peak"]
              for r in subset) for x in POLICIES}, {x: sum(r[x] for r in subset) for x in counts})


def validate(frozen, key, decision, action, expected, warmed):
    info = c.read(OUT / action / (key + ".json"))
    task = frozen["plan"]["tasks"][key]
    assert info["key"] == key and info["inputs"] == measure.inputs()
    orders = frozen["plan"]["orders"][action]
    assert len(orders) == len(info["samples"]) == len(orders[0])+1
    assert set(orders[0]) == set(info["commands"])
    for a, bname in combinations(orders[0], 2):
        assert sum(order.index(a) < order.index(bname) for order in orders[1:]) == len(orders[0])//2
    for label, recorded in info["commands"].items():
        cmd = measure.command(label, decision, "build" if action=="build" else "emit-llvm", frozen["tools"]["rustc"])
        # Temporary restore directories can differ. Require the exact command
        # and the same project-relative paths for every repository artifact.
        parent = Path(frozen["tools"]["host"]["binaries"][c.R]["file"]).parents[2]
        assert [x.replace(str(lab.ROOT), str(parent), 1) for x in cmd] == recorded
    series = []
    for i, (row, order) in enumerate(zip(info["samples"], orders)):
        assert row["order"] == order and set(row["results"]) == set(order)
        sample = {}
        for label in order:
            item = row["results"][label]
            assert item["output"][0] == 0
            err = f"P14 {decision['bounded']}\n".encode() if label == "live" else b""
            assert item["output"][2] == lab.digest(err)
            metrics = item["metrics"]
            assert len(metrics) == 4 and min(metrics[:2]) > 0 and min(metrics) >= 0
            sample[label] = metrics
            if action == "emit":
                assert item["output"][1] == expected[1]
            else:
                assert len(item["app"]) == 64 and item["size"] > 0
                tests = task["tests"][:1] if i else task["tests"]
                assert item["runs"] == [[0, test["output"], EMPTY] for test in tests]
                if not i and not task["edited"]:
                    warmed[task["name"], label] = item["app"]
                assert item["prior"] == (warmed[task["name"], label] if task["edited"] else None)
        if action == "build":
            for group in (("live", "direct", "fixed", "base", "C8", "hostoff"), ("off", "matched_off")):
                assert len({row["results"][label]["app"] for label in group}) == 1
        if i:
            series.append(dict(metrics=sample))
    return series, info["samples"][1:]


def summarize(key, action, series, samples, policy):
    results = []
    for arm in series[0]["metrics"]:
        item = dict(case=key, action=action, arm=arm, selected=ARMS[policy["bounded"]])
        for column, name, scale in ((0, "ms", 1e6), (1, "MiB", 2**20)):
            values = [row["metrics"][arm][column]/scale for row in series]
            q1, center, q3 = quantiles(values, n=4, method="inclusive")
            item.update({name: round(center, 6), name+"_q1": round(q1, 6), name+"_q3": round(q3, 6)})
        item["app_bytes"] = (median(s["results"][arm]["size"] for s in samples)
                             if action == "build" else "")
        results.append(item)
    return results


def comparisons(key, action, series, policy):
    direct = "direct" if action == "build" else ARMS[policy["bounded"]]
    fixed = "fixed" if action == "build" else ARMS[policy["fixed"]]
    pairs = [("live", arm) for arm in series[0]["metrics"] if arm != "live"]
    pairs += [(direct, fixed), (direct, "base"), ("C8", "hostoff")]
    if action == "build":
        pairs += [("checked", "rust"), ("C8", "off"), ("base", "off"), ("fixed", "off")]
    else:
        pairs += [("C8", "R"), (direct, "R")]
    for candidate, baseline in dict.fromkeys(pairs):
        if candidate == baseline:
            continue
        row = dict(case=key, action=action, candidate=candidate, baseline=baseline)
        for column, name, scale in ((0,"ms",1e6), (1,"MiB",2**20)):
            stats = paired(series, baseline, candidate, column, scale)
            row.update({name + "_" + k: v for k,v in stats.items()})
        yield row


def ceiling(key, series, choice):
    centers = {label: median(s["metrics"][label][0] for s in series) for label in BUILD}
    bound = min(centers[label] for label in ("off", "rust"))
    item = dict(case=key, selected=ARMS[choice["bounded"]])
    for arm in BUILD:
        item[arm+"_ms"] = round(centers[arm]/1e6, 6)
    for arm in ("off", "rust", "checked", "matched_off", "fixed", "direct"):
        item["ratio_"+arm] = round(centers["live"]/centers[arm], 7)
    for arm in ("live", "direct", "fixed", "base", "C8"):
        item[arm+"_ceiling"] = round(centers[arm]/bound, 7)
    item["pass"] = centers["live"] <= plan.LIMIT*bound
    return item


def timings(frozen, choices, profiles):
    limits, metrics, pairs, warmed = [], [], [], {}
    for action in ("build", "emit"):
        for key in sorted(choices):
            if action=="emit" and key.endswith("-edit"):
                continue
            policy = choices[key][str(fit.BUDGET)]
            series, samples = validate(frozen, key, policy, action, profiles[key]["expected"], warmed)
            if action == "build":
                limits.append(ceiling(key, series, policy))
            metrics += summarize(key, action, series, samples, policy)
            pairs += list(comparisons(key, action, series, policy))
    old.m.write_csv(OUT / "timings.csv", metrics)
    old.m.write_csv(OUT / "comparisons.csv", pairs)
    old.m.write_csv(OUT / "build.csv", limits)
    print("Build ceiling", sum(row["pass"] for row in limits), "of", len(limits),
          "max ratio", max(row["live_ceiling"] for row in limits))


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Enable assertions")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--replay", action="store_true", help="check local executables and rerun choices")
    replay = parser.parse_args().replay
    inputs = controls(replay)
    leave_one_out(replay)
    ranking(*inputs)
    timings(*inputs)
    stress.verify()
    tokens.verify(replay)
