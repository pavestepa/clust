"""Secondary falsification tests for the frozen source marker, outside the build cohort."""
from pathlib import Path

import lab
import p13_measure
import p14_measure as measure
from p14_plan import ARMS, OUT, ROOT, LAUNCH, b, c, cases, fit, old, search

INVENTORY = lab.HERE / "checkpoints/c7/inventory.json"
CORPUS = old.OUT / "checks.json"


def extra():
    for name in ("calendar", "runs"):
        for present in (False, True):
            raw = cases.source(name, "cl", False)
            tag = b"Array<" if present else b"array<"
            yield f"{name}-comment-{int(present)}", raw + b"// " + tag + b"\n"
    for name in ("postfix", "intervals"):
        raw = cases.source(name, "cl", False)
        yield name + "-original", raw
        yield name + "-spaced", raw.replace(b"Array<", b"Array <")


def controls():
    return dict(model=lab.sha(OUT / "model.json"), corpus=lab.sha(CORPUS), inputs=lab.sha(INVENTORY),
                choices=lab.sha(OUT / "choices.json"), recipe=lab.sha(Path(__file__)),
                measure=lab.sha(Path(measure.__file__)))


def examples():
    index = c.read(INVENTORY)
    return {k: v for k, v in c.read(CORPUS)["expected"].items() if k.startswith("examples/")}


def variant(path, model, expected):
    raw = path.read_bytes()
    which = fit.group(raw)
    picked = fit.choose(raw, model)
    args = ["emit-llvm", path, *b.FLAGS]
    env = measure.environment("live", "emit")
    _, check, _, err = c.run([c.BINS[c.ON], *args], env, capture=True)
    if expected is not None:
        assert check == expected, path
    _, outcome, _, actual = c.run([LAUNCH, *args], env, capture=True)
    assert outcome[:2] == check[:2] and actual == f"P14 {picked}\n".encode() + err
    cells = {}
    if check[0] == 0:
        for i, name in enumerate(ARMS):
            _, obs, _, trace = c.run([old.folder(i) / "windows", *args], env, capture=True)
            assert obs[:2] == check[:2]
            cells[name] = p13_measure.decode(i, "stress/emit-llvm", trace)["peak"]
    return dict(bucket=which, choice=picked, cl=lab.digest(raw), output=check, peaks=cells)


def run():
    model = c.read(OUT / "model.json")["model"]
    index = c.read(INVENTORY)
    results = {}
    for key, expected in examples().items():
        path = lab.REFERENCE / key
        assert lab.sha(path) == index[key]["source"]
        results[key] = variant(path, model, expected)
    scratch = ROOT / "hint.cl"
    for key, raw in extra():
        scratch.write_bytes(raw)
        results[key] = variant(scratch, model, None)
    return dict(inputs=controls(), cases=results)


def verify():
    receipt = c.read(OUT / "stress.json")
    assert receipt["inputs"] == controls()
    model = c.read(OUT / "model.json")["model"]
    index = c.read(INVENTORY)
    extra_sources = dict(extra())
    known = examples()
    assert set(receipt["cases"]) == known.keys() | extra_sources.keys() and len(known) == 43
    rows = []
    for key, row in receipt["cases"].items():
        if key in known:
            assert row["output"] == known[key] and row["cl"] == index[key]["source"]
            if row["output"][0]:
                assert not row["peaks"]
                continue
        else:
            assert row["cl"] == lab.digest(extra_sources[key]) and row["output"][0] == 0
            assert row["bucket"] == fit.group(extra_sources[key])
        profile = search.menu(model["tables"][row["bucket"]], budget=fit.BUDGET)
        assert row["choice"] == profile.exhaustive()
        peaks = row["peaks"]
        assert set(peaks) == set(ARMS) and min(peaks.values()) > 0
        best = min((m for m in range(8) if profile.legal(m)), key=lambda m: search.rank(m, peaks[ARMS[m]]))
        chosen = ARMS[row["choice"]]
        fixed = ARMS[model["fixed"][str(fit.BUDGET)]]
        rows.append(dict(case=key, example=int(key in known), choice=chosen, best=ARMS[best],
                         live=peaks[chosen], minimum=peaks[ARMS[best]], fixed=peaks[fixed],
                         gap_pct=round(100*(peaks[chosen]/peaks[ARMS[best]]-1), 6)))
    for name in ("calendar", "runs"):
        a, b = [receipt["cases"][name + "-comment-" + x] for x in "01"]
        assert a["output"] == b["output"] and a["peaks"] == b["peaks"]
        assert a["choice"] != b["choice"]
    old.m.write_csv(OUT / "stress.csv", rows)
    primary = [r for r in rows if r["example"]]
    assert len(primary) == 39
    print("Secondary examples", len(primary), "optimal", sum(r["live"] == r["minimum"] for r in primary),
          "fixed", sum(r["fixed"] == r["minimum"] for r in primary))


if __name__ == "__main__":
    with c.lock(wait=True):
        c.save(OUT / "stress.json", run())
        verify()
