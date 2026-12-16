"""Recompute medians and paired ratios from a saved or freshly measured run."""
from math import comb
from pathlib import Path
from statistics import median
import argparse
import json

from study import BASE, HERE, OUT, sha


def paired(a, b):
    assert len(a) == len(b)
    ratios = sorted(x[0] / y[0] for x, y in zip(a, b))
    n = len(ratios)
    k = 0
    while k < n // 2 and 2 * sum(comb(n, i) for i in range(k + 1)) / 2**n <= 0.05:
        k += 1
    return median(ratios), ratios[k], ratios[-1-k]


def show(case, samples):
    print(case, "  milliseconds, MiB, peak vector payload in bytes")
    if "prototype" in samples:
        print("Paired time ratio = row / prototype")
    print(f"{'mode':24} {'build':>7} {'run':>7} {'RSS':>7} {'peak Vec':>10}   paired median [interval]")
    for name, s in samples.items():
        build = median(x[0] for x in s["build"]) if "build" in s else 0
        elapsed = median(x[0] for x in s["run"])
        rss = median(x[1] for x in s["run"]) / 2**20
        peak = str(s["storage"]["peak"]) if "storage" in s else "-"
        info = ""
        if name != "prototype" and "prototype" in samples:
            ratio, lo, hi = paired(s["run"], samples["prototype"]["run"])
            info = f"{ratio:.3f} [{lo:.3f}, {hi:.3f}]"
        display = f"{build:.2f}" if build else "-"
        print(f"{name:24} {display:>7} {elapsed:7.3f} {rss:7.2f} {peak:>10}   {info}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, nargs="?", default=OUT)
    directory = parser.parse_args().directory
    data = json.loads((directory / "measurements.json").read_text())
    assert data["base"] == BASE and data["patch"] == sha(HERE / "prototype.patch")

    def related(name):
        part = json.loads((directory / name).read_text())
        assert part["base"] == data["base"] and part["patch"] == data["patch"]
        if "compiler" in part:
            assert part["compiler"] == data["binaries"]["prototype"]
        return part

    for case, work in data["cases"].items():
        samples = work["samples"]
        assert len({samples[name]["source"] for name in ("prototype", "stock", "off")}) == 1
        show(case, samples)
    if (directory / "repeat.json").exists():
        repeat = related("repeat.json")
        assert repeat["binaries"] == data["binaries"]
        assert repeat["cases"].keys() == data["cases"].keys()
        for case, work in repeat["cases"].items():
            before = data["cases"][case]
            assert work["stdout"] == before["stdout"]
            assert work["samples"].keys() == before["samples"].keys()
            for mode, sample in work["samples"].items():
                reference = before["samples"][mode]
                assert sample["source"] == reference["source"]
                assert sample.get("storage") == reference.get("storage")
                for phase in ("build", "run"):
                    assert len(sample[phase]) == len(reference[phase])
            show(f"Repeat {case}", work["samples"])
    if (directory / "application.json").exists():
        app = related("application.json")
        assert app["samples"]["stock"]["source"] == app["samples"]["prototype"]["source"]
        show("LogQuery", app["samples"])
    if (directory / "strategy.json").exists():
        extra = related("strategy.json")
        assert extra["stdout"] == data["cases"]["lookup"]["stdout"]
        show("forced plans", extra["samples"])
        for lang in ("clust", "rust"):
            for kind in ("mod", "mask"):
                growth, reserved = (extra["samples"][f"{lang}-{s}-{kind}"]["run"]
                                    for s in ("grow", "reserve"))
                print(lang, kind, "grow / reserve", *[round(x, 3) for x in paired(growth, reserved)])
    if (directory / "capacity.json").exists():
        for case in related("capacity.json")["cases"]:
            show(f"Filter with {case['count']} outputs", case["samples"])
    if (directory / "scale.json").exists():
        scale = related("scale.json")
        print("Functions, compiler, emit-llvm wall time and PURO time in ms")
        for case in scale["cases"]:
            label = "forward" if case["forward"] else "scalar"
            for mode, sample in case["samples"].items():
                print(label, case["functions"], mode,
                      *[round(median(x[j] for x in sample["values"]), 3) for j in (0, 1)])
        print("512 helpers", [v["diagnostic"] for v in scale["limit"]["rejected"]])
        print("Raised limit", scale["limit"]["controls"])
    if (directory / "checks.json").exists():
        checks = related("checks.json")
        assert checks["binaries"] == data["binaries"]
        for key in ("folds", "projections", "structures", "concurrency"):
            print(key, len(checks[key]))
        for suite in checks["corpus"]:
            print("overflow", suite["checks"], suite["count"], "programs",
                  len(suite["unsupported"]), "unsupported. IR changed", suite["changed_ir"])


if __name__ == "__main__":
    main()
