"""Secondary checks for rule order and the search limit. Never used to choose a build."""
from itertools import permutations
from pathlib import Path

import lab
import p13_search as search
from p13_build import ARMS, OUT, c, m


def inputs():
    return dict(recipe=lab.sha(Path(__file__)), choices=lab.sha(OUT / "choices.json"),
                selector=lab.sha(OUT / "selector.json"), joint=lab.sha(OUT / "joint.json"))


def tests():
    single = c.read(OUT / "singles.json")
    for key in sorted(c.read(OUT / "choices.json")["decisions"]):
        for budget in (1, 2, 3):
            menu = search.menu(single[key], budget=budget)
            for order in permutations(range(3)):
                # The actual three rules are independent for legality.
                assert all(not need and not conflict for _, need, conflict, _ in menu.rules)
                reordered = search.Menu(menu.base, tuple(menu.rules[i] for i in order), budget)
                for limit in range(1, 9):
                    yield key, budget, order, reordered, limit


def run():
    assert lab.sha(search.EXE) == c.read(OUT / "selector.json")["modes"]["optimize"]["exe"]
    batch = [(menu, limit) for _, _, _, menu, limit in tests()]
    results, elapsed = search.run(batch)
    assert results == search.run(batch)[0]
    return dict(inputs=inputs(), batch_ns=elapsed,
                results=[[row["mask"], row["visits"], row["limited"]] for row in results])


def verify(replay=False):
    data = c.read(OUT / "sensitivity.json")
    assert data["inputs"] == inputs() and data["batch_ns"] > 0
    if replay:
        assert data["results"] == run()["results"]
    gold = c.read(OUT / "choices.json")["decisions"]
    singles = c.read(OUT / "singles.json")
    joint = c.read(OUT / "joint.json")["cases"]
    assert len(data["results"]) == len(gold) * 3 * 6 * 8
    groups = {}
    for test, (choice, visits, limited) in zip(tests(), data["results"]):
        key, budget, order, menu, limit = test
        assert menu.legal(choice) and 1 <= visits <= limit and (not limited or visits == limit)
        assert choice == menu.exhaustive() or limited
        if limit == search.LIMIT and order == (0, 1, 2):
            assert choice == gold[key][str(budget)]["mask"]
        canonical = sum(1 << original for i, original in enumerate(order) if choice & (1 << i))
        cells = {**singles[key], **joint[key]}
        actual = cells[ARMS[canonical]]["peak"]
        best = min(cells[name]["peak"] for i, name in enumerate(ARMS) if bin(i).count("1") <= budget)
        groups.setdefault((key, budget, limit), []).append((actual, best, limited))
    rows = []
    for (key, budget, limit), samples in groups.items():
        assert len(samples) == 6 and len({x[1] for x in samples}) == 1
        best = samples[0][1]
        worst = max(x[0] for x in samples)
        rows.append(dict(case=key, budget=budget, limit=limit,
            optimal_orders=sum(x[0] == best for x in samples), truncated=sum(x[2] for x in samples),
            best_peak=best, worst_peak=worst, worst_gap_pct=round(100*(worst/best-1), 6)))
    m.write_csv(OUT / "sensitivity.csv", rows)
    for budget in (1, 2, 3):
        print("Optimal by visit limit, budget", budget,
              [sum(row["optimal_orders"] for row in rows if row["budget"] == budget and row["limit"] == k)
               for k in range(1, 9)])


if __name__ == "__main__":
    c.save(OUT / "sensitivity.json", run())
    verify()
