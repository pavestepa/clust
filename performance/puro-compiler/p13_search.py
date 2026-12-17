"""Run the native Clust selector and check it against an independent enumeration."""
from dataclasses import dataclass
from itertools import product
from pathlib import Path
import random

import lab
from p13_build import ARMS, OUT, ROOT, SRC, b, c, driver

LIMIT = 6
SINGLES = (0, 1, 2, 4)
SEED = 181226
SOURCE = SRC / "search.cl"
EXE = ROOT / "search"


@dataclass(frozen=True)
class Menu:
    base: tuple
    # (price, prerequisite mask, conflict mask, single-rule phase peaks)
    rules: tuple
    budget: int

    def encode(self, limit):
        words = [len(self.rules), len(self.base), self.budget, limit, *self.base]
        for cost, need, conflict, row in self.rules:
            assert len(row) == len(self.base)
            words.extend([cost, need, conflict, *row])
        return " ".join(map(str, words))

    def legal(self, mask):
        cost = 0
        if not 0 <= mask < 1 << len(self.rules):
            return False
        for i, (price, need, conflict, _) in enumerate(self.rules):
            if mask & (1 << i):
                if mask & need != need or mask & conflict:
                    return False
                cost += price
        return cost <= self.budget

    def project(self, mask):
        assert self.legal(mask)
        return tuple(max(0, v + sum(rule[3][j] - v for i, rule in enumerate(self.rules)
                                  if mask & (1 << i))) for j, v in enumerate(self.base))

    def score(self, mask):
        return rank(mask, max(self.project(mask)))

    def exhaustive(self):
        return min((x for x in range(1 << len(self.rules)) if self.legal(x)), key=self.score)

    def greedy(self):
        # Re-evaluate the highest phase after each accepted step.
        chosen = 0
        while True:
            neighbors = [chosen | (1 << i) for i in range(len(self.rules))]
            best = min((m for m in [chosen, *neighbors] if self.legal(m)), key=self.score)
            if chosen == best:
                return chosen
            chosen = best


def rank(mask, peak):
    return peak, bin(mask).count("1"), mask


def menu(profiles, collapse=False, budget=3):
    assert set(profiles) == {ARMS[i] for i in SINGLES}
    def vector(i):
        peaks = tuple(profiles[ARMS[i]]["phases"])
        return (max(peaks),) if collapse else peaks
    return Menu(vector(0), tuple((1, 0, 0, vector(i)) for i in SINGLES[1:]), budget)


def run(batch, exe=EXE):
    raw = "\n".join([str(len(batch)), *(obj.encode(limit) for obj, limit in batch)]) + "\n"
    metrics, obs, out, err = c.run([exe], c.env("off"), data=raw.encode(), capture=True)
    assert obs[0] == 0 and not err, (obs, err[:250])
    values = list(map(int, out.split()))
    assert len(values) == 4 * len(batch)
    rows = []
    for i, (obj, limit) in enumerate(batch):
        mask, peak, visits, limited = values[4*i:4*i+4]
        assert obj.legal(mask) and peak == obj.score(mask)[0]
        assert 0 <= visits <= limit and limited in (0, 1)
        assert not limited or visits == limit
        rows.append(dict(mask=mask, predicted=peak, visits=visits, limited=bool(limited)))
    return rows, metrics[0]


def trials():
    # Equal peaks can hide a useful combination from both one-step heuristics.
    yield Menu((100, 100), ((1, 0, 0, (60, 100)), (1, 0, 0, (100, 60))), 2)
    # A temporarily worse prerequisite unlocks a cheaper legal combination.
    yield Menu((70,), ((1, 0, 0, (80,)), (1, 1, 0, (20,)), (1, 0, 3, (40,))), 2)
    yield Menu((100,), ((2, 0, 0, (70,)), (1, 0, 1, (70,))), 2)
    yield Menu((100,), ((2, 0, 0, (10,)), (1, 0, 0, (90,))), 1)
    yield Menu((100,), ((1, 0, 0, (5,)), (1, 0, 0, (5,))), 2)
    yield Menu((10**15, 0), (), 0)
    rng = random.Random(SEED)
    for n, width in product(range(1, 10), (1, 2, 5, 9)):
        for _ in range(16):
            def vector():
                return tuple(rng.randrange(0, 128) for _ in range(width))
            rules = []
            for i in range(n):
                need = rng.randrange(1 << i) if rng.randrange(4) == 0 else 0
                conflict = rng.randrange(1 << i) & ~need if rng.randrange(3) == 0 else 0
                rules.append((rng.randrange(1, 4), need, conflict, vector()))
            yield Menu(vector(), tuple(rules), rng.randrange(2*n+1))


def exercise(exe):
    cases = list(trials())
    exact = [obj.exhaustive() for obj in cases]
    assert exact[:6] == [3, 3, 1, 2, 3, 0]
    assert cases[0].greedy() == 0 and cases[1].greedy() == 4
    batch = [(obj, limit) for obj in cases for limit in (0, 1, LIMIT, 1 << len(obj.rules))]
    rows, _ = run(batch, exe)
    assert rows == run(batch, exe)[0]
    for i, (obj, best) in enumerate(zip(cases, exact)):
        fallback, one, bounded, completed = rows[4*i:4*i+4]
        assert fallback["mask"] == one["mask"] == 0
        assert not completed["limited"] and completed["mask"] == best
        if not bounded["limited"]:
            assert bounded["mask"] == best
        assert obj.score(best) <= obj.score(bounded["mask"]) <= obj.score(0)
    return dict(seed=SEED, menus=len(cases), evaluations=len(rows), repeat_digest=lab.digest(str(rows).encode()),
        bounded_matches=sum(rows[4*i+2]["mask"] == v for i, v in enumerate(exact)),
        limited=sum(row["limited"] for row in rows[2::4]), exact_digest=lab.digest(str(exact).encode()))


def build():
    tests = {}
    for mode in ("off", "optimize"):
        exe = EXE if mode == "optimize" else ROOT / "search-off"
        env = dict(c.env(mode), PATH="/usr/bin:/bin")
        _, emitted = c.run([driver(7), "emit-llvm", SOURCE, *b.FLAGS], env)
        assert emitted[0] == 0 and emitted[2] == lab.digest(b"")
        _, result, _, err = c.run([driver(7), "build", SOURCE, *b.FLAGS, "-o", exe], env, capture=True)
        assert result[0] == 0, err[:500]
        tests[mode] = dict(ir=emitted[1], exe=lab.sha(exe), checks=exercise(exe))
    assert tests["off"]["checks"] == tests["optimize"]["checks"]
    c.save(OUT / "selector.json", dict(source=lab.sha(SOURCE), recipe=lab.sha(Path(__file__)),
        host=lab.sha(driver(7)), modes=tests))
    print(tests["optimize"]["checks"], flush=True)


if __name__ == "__main__":
    build()
