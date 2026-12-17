"""Commit choices from isolated profiles before evaluating joint plans."""
from pathlib import Path

import c6_compare
import lab
import p9_measure
import p13_build as build
import p13_search as search
from p13_build import ARMS, OUT, ROOT, REUSE, SHARE, b, bench, c, driver, folder, r

PHASES = ["frontend", "planning", "abi", "emission", "finish"]
JOINT = (3, 5, 6, 7)
ROUNDS = 10
EMPTY = lab.digest(b"")


def spec():
    ctrl = c.read(r.OUT / "allocations.json")
    return dict(build=lab.sha(OUT / "build.json"), selector=lab.sha(OUT / "selector.json"),
        recipe=lab.sha(Path(__file__)), inputs=lab.sha(b.OUT / "plan.json"),
        cases={k: v["output"] for k, v in ctrl.items()}, flags=b.FLAGS, target="optimize",
        phases=PHASES, primary="peak_live_bytes", ties=["rule_count", "mask"],
        features=[ARMS[i] for i in search.SINGLES], evaluation=[ARMS[i] for i in JOINT],
        rules=["P9", "P10", "P11"], price=[1, 1, 1], budgets=[1, 2, 3], primary_budget=3,
        visits=search.LIMIT, rounds=ROUNDS, fields=["elapsed_ns", "rss_bytes", "user_ns", "system_ns"],
        full_timing="base plus distinct scalar, greedy and bounded selections",
        smaller_timing="all eight combinations", warmups=1)


def check():
    bench.verify_build()
    record = c.read(OUT / "build.json")
    assert record == build.receipt()
    selection = c.read(OUT / "selector.json")
    assert selection["host"] == lab.sha(driver(7)) and selection["source"] == lab.sha(search.SOURCE)
    assert selection["recipe"] == lab.sha(Path(search.__file__))
    assert selection["modes"]["optimize"]["exe"] == lab.sha(search.EXE)
    for i, old in build.records().items():
        assert record["arms"][ARMS[i]]["driver"] == old["binary"]


def corpus():
    source = lab.HERE / "checkpoints/c7/inventory.json"
    inv = c.read(source)
    gold = c.read(b.OUT / "checks.json")["corpus"]
    assert lab.sha(source) == gold["inventory"]
    results = {}
    for key, path, status in c6_compare.sources():
        assert inv[key]["source"] == lab.sha(path)
        for mask, label in enumerate(ARMS):
            _, obs = p9_measure.observe(driver(mask), "emit-llvm", path)
            assert obs[0] == status and obs == gold["expected"][key], (label, key, obs)
            assert results.setdefault(key, obs) == obs
    assert results == gold["expected"] and len(results) == 109
    c.save(OUT / "checks.json", dict(arms=list(ARMS), inventory=lab.sha(source),
           build=lab.sha(OUT / "build.json"), expected=results))
    print("C7 corpus", len(results), "per arm", flush=True)


def decode(mask, key, err):
    stats, *events = sorted(err.decode().splitlines())
    count, requested, peak, final = map(int, stats.split())
    assert final == 0 and 0 < peak <= requested
    windows = events.pop().split()
    assert windows[0] == "P13" and len(windows) == 10
    phases = list(map(int, windows[1:6]))
    visits = list(map(int, windows[6:]))
    assert max(phases) == peak and visits == [int(key.endswith("/emit-llvm"))]*4, (key, visits)
    physical, decisions = [], ""
    if mask & SHARE:
        tag, seen, equal = events.pop(0).split()
        assert tag == "P10"
        physical = [int(seen), int(equal)]
    if mask & REUSE and events:
        tag, decisions = events.pop(0).split()
        assert tag == "P11" and set(decisions) <= {"0", "1"}
    assert not events
    return dict(count=count, requested=requested, peak=peak, final=final,
                phases=phases, visits=visits, physical=physical, decisions=decisions)


def profile(masks, paths, plan):
    rows = {}
    for mask in masks:
        label = ARMS[mask]
        for key, path in paths.items():
            _, obs, _, err = p9_measure.observe(folder(mask) / "windows", key, path, True)
            assert obs[:2] == [0, plan["cases"][key]], (label, key, obs, err[:250])
            row = decode(mask, key, err)
            rows.setdefault(key, {})[label] = dict(output=obs[1], **row)
            if key == bench.FULL:
                print(label, row["phases"], flush=True)
    return rows


def select(profiles):
    batch, keys = [], []
    for key, inputs in sorted(profiles.items()):
        if not key.endswith("/emit-llvm"):
            continue
        for budget in (1, 2, 3):
            obj = search.menu(inputs, budget=budget)
            keys.append((key, budget))
            batch.append((obj, search.LIMIT))
    rows, elapsed = search.run(batch)
    result = {}
    for (key, budget), (obj, _), row in zip(keys, batch, rows):
        scalar = search.menu(profiles[key], collapse=True, budget=budget)
        result.setdefault(key, {})[str(budget)] = dict(**row, scalar=scalar.greedy(),
            greedy=obj.greedy(), exhaustive_model=obj.exhaustive())
    return result, elapsed


def orders(key, selection):
    primary = selection["3"]
    # Reversed pairs balance order even when two methods choose the same cell.
    masks = (sorted({0, primary["scalar"], primary["greedy"], primary["mask"]})
             if key == bench.FULL else list(range(8)))
    names = [ARMS[i] for i in masks]
    n = len(names)
    order = [0] + [(j+1)//2 if j % 2 else n-j//2 for j in range(1, n)]
    return [names] + [[names[(j+i) % n] for j in order[::step]]
                      for i in range(ROUNDS//2) for step in (1, -1)]


def timed(paths, plan, choices):
    for key, selection in choices.items():
        dest = OUT / "pairs" / (key.replace("/", "-") + ".json")
        rows = c.read(dest) if dest.exists() else []
        for j, order in enumerate(orders(key, selection)):
            if j < len(rows):
                assert rows[j]["order"] == order and rows[j]["output"] == plan["cases"][key]
                continue
            metrics = {}
            for name in order:
                values, obs = p9_measure.observe(driver(ARMS.index(name)), key, paths[key])
                assert obs == [0, plan["cases"][key], EMPTY], (name, key, obs)
                metrics[name] = values
            rows.append(dict(metrics=metrics, order=order, output=plan["cases"][key]))
            c.save(dest, rows)
            if key == bench.FULL or j == ROUNDS:
                print(key, j, *(f"{k} {v[0]/1e6:.1f}ms {v[1]/2**20:.1f}MiB"
                                for k, v in metrics.items()), flush=True)


def main():
    check()
    plan = spec()
    if (OUT / "plan.json").exists():
        assert c.read(OUT / "plan.json") == plan
    else:
        c.save(OUT / "plan.json", plan)
    paths = bench.paths()
    assert set(plan["cases"]) == set(paths) and len(paths) == 37
    corpus()
    single = OUT / "singles.json"
    choice = OUT / "choices.json"
    if not single.exists():
        c.save(single, profile(search.SINGLES, paths, plan))
    decisions, elapsed = select(c.read(single))
    frozen = dict(plan=lab.sha(OUT / "plan.json"), singles=lab.sha(single), decisions=decisions)
    if not choice.exists():
        c.save(choice, dict(**frozen, batch_elapsed_ns=elapsed))
    saved = c.read(choice)
    assert all(saved[k] == v for k, v in frozen.items())
    print("Frozen choices", decisions[bench.FULL], flush=True)
    joint = OUT / "joint.json"
    if not joint.exists():
        c.save(joint, dict(choices=lab.sha(choice), cases=profile(JOINT, paths, plan)))
    assert c.read(joint)["choices"] == lab.sha(choice)
    timed(paths, plan, decisions)
    check()
    assert spec() == plan


if __name__ == "__main__":
    with c.lock(wait=True):
        main()
