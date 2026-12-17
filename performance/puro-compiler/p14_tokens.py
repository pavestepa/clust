"""Test whether the existing Clust lexer removes surface-spelling sensitivity."""
from pathlib import Path
import shutil

import lab
import p14_stress as stress
from p14_plan import ARMS, OUT, ROOT, SELECT, b, cases, c, driver, fit, search

MODULES = ("alphabet", "lexer", "source", "diagnostic", "cursor")
WORK = ROOT / "tokens"
EXE = WORK / "choose"
PROBES = [
    ('// Array<u8>', False), ('let s = "Array<x>";', False), ('BigArray<T>', False),
    ('Array <u8>', True), ('Array<Array<u8>>', True), ('Array', False),
    ('Array\n<usize>', True), ('ArrayStuff Array<X>', True),
]


def generated():
    original = fit.render(c.read(OUT / "model.json")["model"])
    return ((fit.SRC / "lexical.cl").read_text() + "\n" +
            original[original.index("class Menu"):original.index("// Cheap source hint")] +
            original[original.index("fn main():"):])


def modules():
    return [lab.HERE / "clust" / (name + ".cl") for name in MODULES]


def inputs():
    return dict(script=lab.sha(Path(__file__)), sources={p.name: lab.sha(p) for p in modules()},
                code=lab.digest(generated().encode()), model=lab.sha(OUT / "model.json"),
                stress=lab.sha(OUT / "stress.json"), plan=lab.sha(OUT / "plan.json"))


def prepare():
    WORK.mkdir(parents=True, exist_ok=True)
    for path in modules():
        shutil.copyfile(path, WORK / path.name)
    source = WORK / "main.cl"
    source.write_text(generated())
    _, result, _, err = c.run([driver(7), "build", source, *b.FLAGS, "-o", EXE],
                              dict(c.env("optimize"), PATH="/usr/bin:/bin"), capture=True)
    assert result[0] == 0, err[:1500]


def sources():
    for key, info in c.read(OUT / "plan.json")["plan"]["tasks"].items():
        yield key, cases.source(info["name"], "cl", info["edited"])
    for key in stress.examples():
        yield key, (lab.REFERENCE / key).read_bytes()
    yield from stress.extra()
    for i, (probe, _) in enumerate(PROBES):
        yield "probe-" + str(i), probe.encode()


def run():
    results = {}
    for key, data in sources():
        _, obs, out, err = c.run([EXE], c.env("off"), data=data, capture=True)
        assert not obs[0] and not err
        results[key] = dict(cl=lab.digest(data), choice=int(out))
    return results


def verify(replay=False):
    data = c.read(OUT / "tokens.json")
    assert data["inputs"] == inputs()
    observed = data["results"]
    if replay:
        assert data["binary"] == lab.sha(EXE) and observed == run()
    stress_rows = c.read(OUT / "stress.json")["cases"]
    tasks = c.read(OUT / "plan.json")["plan"]["tasks"]
    model = c.read(OUT / "model.json")["model"]
    options = [search.menu(model["tables"][key], budget=fit.BUDGET).exhaustive() for key in fit.GROUPS]
    assert set(observed) == (tasks.keys() | stress_rows.keys() | {"probe-"+str(i) for i in range(len(PROBES))})
    differences = []
    for key, row in observed.items():
        assert row["choice"] in options
        if key.startswith("probe-"):
            text, expected = PROBES[int(key.split("-")[1])]
            assert row["cl"] == lab.digest(text.encode()) and row["choice"] == options[int(expected)]
            continue
        if key in tasks:
            assert row["cl"] == tasks[key]["cl"]
            prior = options[fit.GROUPS.index(tasks[key]["bucket"])]
        else:
            assert row["cl"] == stress_rows[key]["cl"]
            prior = stress_rows[key]["choice"]
        if prior != row["choice"]:
            differences.append(key)
    for name in ("calendar", "runs"):
        assert all(observed[name+"-comment-"+str(i)]["choice"] == options[0] for i in range(2))
    for name in ("postfix", "intervals"):
        assert all(observed[name+"-"+kind]["choice"] == options[1] for kind in ("original", "spaced"))
    print("Lexical choices", len(observed), "differences", differences)


if __name__ == "__main__":
    with c.lock(wait=True):
        prepare()
        c.save(OUT / "tokens.json", dict(inputs=inputs(), binary=lab.sha(EXE), results=run()))
        verify()
