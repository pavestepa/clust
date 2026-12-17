"""Freeze a deterministic two-group cost table using only the P13 calibration split."""
from fractions import Fraction
import os
from pathlib import Path
import shlex
from statistics import median

import lab
import p13_build as old
import p13_search as search
from p13_build import ARMS, b, bench, c, driver

ROOT = lab.OUT / "p14"
SRC = lab.HERE / "p14"
OUT = Path(os.environ.get("PURO_P14_DIR", old.OUT.parent / "p14")).resolve()
TRAIN = ("branches/8", "chain/256", "compiler/full", "database", "generic/64",
         "graph", "invoice/clean", "literal/4096", "todo-pg")
KEYS = [x + "/emit-llvm" for x in TRAIN]
GROUPS = ("plain", "array")
MARKER = b"Array<"
SCALE = 1_000_000
BUDGET = 2
SELECT = ROOT / "select"
LAUNCH = ROOT / "launch"
EMPTY = lab.digest(b"")


def group(source):
    return GROUPS[int(MARKER in source)]


def collect():
    paths = bench.paths()
    frozen = c.read(old.m.BASE / "p7/plan.json")["inputs"]
    rows = {}
    for key in KEYS:
        path = paths[key]
        assert lab.sha(path) == frozen[key]
        if path.suffix == ".toml":
            path = path.parent / "src/main.cl"
        rows[key] = dict(source=lab.sha(path), bucket=group(path.read_bytes()))
    return rows


def fit(rows):
    assert set(rows) == set(KEYS)
    singles = c.read(old.OUT / "singles.json")
    joint = c.read(old.OUT / "joint.json")["cases"]
    assert all(set(singles[k]) == {ARMS[i] for i in search.SINGLES} for k in rows)

    def estimate(keys, reduce):
        def entry(name, j):
            values = [Fraction(singles[k][name]["phases"][j], singles[k]["base"]["peak"]) for k in keys]
            return round(reduce(values) * SCALE)
        return {ARMS[i]: dict(phases=[entry(ARMS[i], j) for j in range(5)]) for i in search.SINGLES}

    def table(reduce):
        return {g: estimate([k for k in KEYS if rows[k]["bucket"] == g], reduce) for g in GROUPS}

    # Strong fixed control. Only this comparator can see joint calibration cells.
    fixed = {}
    for budget in (1, 2, 3):
        legal = [i for i in range(8) if bin(i).count("1") <= budget]
        losses = {i: Fraction(0) for i in legal}
        for key in KEYS:
            cells = {**singles[key], **joint[key]}
            best = min(cells[ARMS[i]]["peak"] for i in legal)
            for i in legal:
                losses[i] += Fraction(cells[ARMS[i]]["peak"], best) - 1
        fixed[str(budget)] = min(legal, key=lambda i: search.rank(i, losses[i]))
    return dict(train=rows, scale=SCALE, marker=MARKER.decode(), tables=table(median),
                pooled=estimate(KEYS, median), mean=table(lambda xs: sum(xs)/len(xs)), fixed=fixed,
                hashes={p: lab.sha(old.OUT / p) for p in ("singles.json", "joint.json", "build.json")},
                selector=lab.sha(search.SOURCE), source=lab.sha(SRC / "choose.cl"), recipe=lab.sha(Path(__file__)))


def render(model):
    # Reuse the entire bounded search implementation, including its limit and tie rules.
    program = search.SOURCE.read_text()
    search_class = program[program.index("class Search {"):program.index("fn main():")]
    parts = [(SRC / "choose.cl").read_text(), search_class, "fn coefficients(arrays: bool): Menu {"]
    for g in reversed(GROUPS):
        obj = search.menu(model["tables"][g], budget=BUDGET)
        delta = [v - obj.base[j] for rule in obj.rules for j, v in enumerate(rule[3])]
        if g == "array":
            parts.append("    if arrays {")
        pad = "        " if g == "array" else "    "
        for name, values in (("base", obj.base), ("delta", delta)):
            parts.append(f"{pad}var {name}: Array<i64> = [];")
            parts.extend(f"{pad}{name}.push({v});" for v in values)
        parts.append(pad + "return Menu.new(base, delta);")
        if g == "array":
            parts.append("    }")
    return "\n".join([*parts, "}", ""])


def launcher():
    # Report the actual mask separately from compiler stdout on every invocation.
    branches = [f"    {i}) exe={shlex.quote(str(driver(i)))} ;;" for i in range(8)
                if bin(i).count("1") <= BUDGET]
    return "\n".join(["#!/bin/sh", "set -eu", 'choice=$(' + shlex.quote(str(SELECT)) + ' < "$2")',
                      'case "$choice" in', *branches, "    *) exit 70 ;;", "esac",
                      'echo "P14 $choice" >&2', 'exec "$exe" "$@"', ""])


def choose(source, model, selector=SELECT):
    _, obs, out, err = c.run([selector], c.env("off"), data=source, capture=True)
    assert obs[0] == 0 and not err
    obj = search.menu(model["tables"][group(source)], budget=BUDGET)
    mask = int(out)
    assert obj.legal(mask) and mask == obj.exhaustive()
    return mask


def build():
    ROOT.mkdir(exist_ok=True, parents=True)
    assert not (OUT / "plan.json").exists(), "Use a fresh output directory for another experiment"
    assert lab.sha(search.SOURCE) == c.read(old.OUT / "selector.json")["source"]
    record = c.read(old.OUT / "build.json")
    for i, name in enumerate(ARMS):
        assert lab.sha(driver(i)) == record["arms"][name]["driver"]
        assert lab.sha(old.folder(i) / "windows") == record["arms"][name]["windows"]
    model = fit(collect())
    source = ROOT / "select.cl"
    source.write_text(render(model))
    LAUNCH.write_text(launcher())
    LAUNCH.chmod(0o755)
    probes = [b"", b"A", b"Array", b"Array<", b"x AArray<i32>", b"array<",
              b"Array <u8>", b"// Array<", bytes(range(256)) + b"Array<", b"\0" * 8192]
    modes = {}
    for mode in ("off", "optimize"):
        exe = SELECT if mode == "optimize" else ROOT / "select-off"
        env = dict(c.env(mode), PATH="/usr/bin:/bin")
        _, status, _, error = c.run([driver(7), "build", source, *b.FLAGS, "-o", exe], env, capture=True)
        assert not status[0], error[:1500]
        modes[mode] = dict(binary=lab.sha(exe), masks=[choose(x, model, exe) for x in probes])
    assert modes["optimize"]["masks"] == modes["off"]["masks"]
    menus = [(search.menu(model["tables"][g], budget=k), search.LIMIT) for g in GROUPS for k in (1,2,3)]
    result, _ = search.run(menus)
    assert all(row["mask"] == obj.exhaustive() for row, (obj, _) in zip(result, menus))
    c.save(OUT / "model.json", dict(model=model, modes=modes, search=result,
                                   generated=lab.sha(source), launcher=lab.sha(LAUNCH)))
    print("Fixed plans", model["fixed"], "calibrated plans", [r["mask"] for r in result])


if __name__ == "__main__":
    with c.lock(wait=True):
        build()
