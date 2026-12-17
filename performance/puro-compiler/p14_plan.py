"""Pin evaluation inputs and predictions before invoking any variant on the test set."""
from pathlib import Path
import subprocess

import lab
import p14_calibrate as fit
import p14_cases as cases
from p14_calibrate import ARMS, OUT, ROOT, SELECT, LAUNCH, b, c, driver, old, search

BUILD = ("live", "direct", "fixed", "base", "C8", "off", "hostoff", "matched_off", "rust", "checked")
EMIT = (*ARMS, "live", "C8", "hostoff", "R")
RUST_FLAGS = ["--edition=2021", "-Copt-level=3", "-Ccodegen-units=1"]
LIMIT = 1.50


def order(labels, index):
    # Alternate forward and reverse circular offsets. Across n rounds each arm
    # occupies every position once and every pair appears in both orders equally.
    n = len(labels)
    assert n % 2 == 0
    if index == 0:
        return list(labels)
    offsets = [(j+1)//2 if j % 2 else -j//2 for j in range(n)]
    return [labels[(index-1+i) % n] for i in offsets]


def procedure():
    return dict(model=lab.sha(OUT / "model.json"), script=lab.sha(Path(__file__)),
        cases=lab.sha(Path(cases.__file__)), oracle=lab.sha(cases.ORACLE), tasks=cases.suite(),
        flags=b.FLAGS, rust_flags=RUST_FLAGS, target="optimize", planning_off=["off", "matched_off"],
        budget=fit.BUDGET, visits=search.LIMIT, primary="clean peak live payload at two rules",
        comparison="vs the best fixed P13 calibration plan by mean relative regret",
        secondary=["full legal ranking", "one and three rules", "edited inputs", "RSS", "elapsed"],
        ceiling=LIMIT, references=["off", "rust"], warmups=1,
        orders={name: [order(labels, i) for i in range(len(labels)+1)]
                for name, labels in (("build", BUILD), ("emit", EMIT))},
        fields=["elapsed_ns", "wait4_rss_bytes", "user_ns", "system_ns"])


def tools():
    meta = c.metadata()
    meta["orders"] = [list(row) for row in meta["orders"]]
    rustc = subprocess.check_output(["rustup", "which", "rustc"], text=True).strip()
    llvm = subprocess.check_output(["xcrun", "--find", "clang"], text=True).strip()
    linker = subprocess.check_output(["xcrun", "--find", "ld"], text=True).strip()
    return dict(host=meta, rustc=rustc, clang=llvm, ld=linker,
                machine=meta["cpu"],
                binaries={label: lab.sha(Path(path)) for label, path in
                          (("rustc", rustc), ("clang", llvm), ("ld", linker), ("shell", "/bin/sh"))})


def check():
    record = c.read(OUT / "model.json")
    assert record["model"] == fit.fit(fit.collect())
    assert record["modes"]["optimize"]["binary"] == lab.sha(SELECT)
    assert lab.sha(LAUNCH) == record["launcher"] and LAUNCH.read_text() == fit.launcher()
    builds = c.read(old.OUT / "build.json")["arms"]
    for i, label in enumerate(ARMS):
        assert lab.sha(driver(i)) == builds[label]["driver"]
        assert lab.sha(old.folder(i) / "windows") == builds[label]["windows"]
    assert lab.sha(search.EXE) == c.read(old.OUT / "selector.json")["modes"]["optimize"]["exe"]
    c8 = c.read(lab.HERE / "checkpoints/c8/build.json")
    assert all(c8["stages"][key]["binary"] == lab.sha(c.BINS[key]) for key in (c.ON, c.OFF))


def predictions(model, tasks, replay):
    rows = {}
    seen = {v["source"] for v in model["train"].values()}
    for key, task in tasks.items():
        assert task["cl"] not in seen
        bucket = task["bucket"]
        row = rows[key] = {}
        for n in (1, 2, 3):
            menu = search.menu(model["tables"][bucket], budget=n)
            scores = {str(i): menu.score(i)[0] for i in range(8) if menu.legal(i)}
            saved = (GROUP_INDEX[bucket]*3) + n - 1
            result = c.read(OUT / "model.json")["search"][saved]
            assert result["mask"] == menu.exhaustive() and result["visits"] <= search.LIMIT
            row[str(n)] = dict(bounded=result["mask"], greedy=menu.greedy(),
                pooled=search.menu(model["pooled"], budget=n).exhaustive(),
                mean=search.menu(model["mean"][bucket], budget=n).exhaustive(),
                fixed=model["fixed"][str(n)], scalar=search.menu(model["tables"][bucket], True, n).greedy(),
                scores=scores)
        if replay:
            raw = cases.source(task["name"], "cl", task["edited"])
            assert fit.choose(raw, model) == row[str(fit.BUDGET)]["bounded"]
    return rows


GROUP_INDEX = {g:i for i,g in enumerate(fit.GROUPS)}


def freeze():
    check()
    spec = procedure()
    record = dict(plan=spec, tools=tools())
    model = c.read(OUT / "model.json")["model"]
    frozen = OUT / "plan.json"
    if not frozen.exists():
        c.save(frozen, record)
    assert c.read(frozen) == record
    choices = dict(plan=lab.sha(frozen), decisions=predictions(model, spec["tasks"], True))
    dest = OUT / "choices.json"
    if not dest.exists():
        c.save(dest, choices)
    assert c.read(dest) == choices
    print("Frozen", len(choices["decisions"]), "clean and edited decisions before profiling")


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Enable assertions")
    with c.lock(wait=True):
        freeze()
