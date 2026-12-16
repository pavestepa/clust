"""Recompute the summary and verify that the four runs used the same compiler."""
import argparse
import json
from pathlib import Path
from statistics import median

from bench import BASE, CASES, OUT, TUNED, paired, sha


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, nargs="?", default=OUT)
    directory = parser.parse_args().directory
    timings, validation, graphs, tuned = [
        json.loads((directory / f"{name}.json").read_text())
        for name in ("timings", "validation", "graphs", "tuned")
    ]
    assert timings["base"] == BASE
    for extra in (validation, graphs, tuned):
        for key in ("base", "before", "current", "runtime", "input"):
            assert extra[key] == timings[key], key
    assert len(graphs["graphs"]) == 36
    assert len(validation["layouts"]) == 30
    assert len(validation["tasks"]) == 27
    assert len(validation["graph"]) == len(validation["gather"]) == 2
    show(timings, CASES)
    print("Gather controls")
    show(tuned, {"gather": TUNED})


def show(timings, cases):
    assert set(timings["cases"]) == set(cases)
    print("case    mode         build ms   run ms    MiB   growth  peak bytes    mode/current run ratio [95% interval]")
    for name, case in timings["cases"].items():
        cl, rs, controls = cases[name]
        samples = case["samples"]
        assert set(samples) == {"before", "current", *controls}
        for mode, s in samples.items():
            assert s["source"] == sha(rs if mode in controls else cl)
            for phase in ("build", "run"):
                assert len(s[phase]) == timings[phase + "s"]
            elapsed = median(v[0] for v in s["run"])
            rss = median(v[1] for v in s["run"]) / 2**20
            build = median(v[0] for v in s["build"])
            ratio, lo, hi = paired(s["run"], samples["current"]["run"])
            allocation = s.get("storage", {})
            requests = allocation.get("vector_requests", "-")
            peak = allocation.get("peak", "-")
            print(f"{name:7} {mode:11} {build:8.2f} {elapsed:8.3f} {rss:6.2f}"
                  f" {requests!s:>8} {peak!s:>11}    {ratio:.3f} [{lo:.3f}, {hi:.3f}]")
        for mode in ("before", "rust"):
            print(f"  current/{mode} build, run, RSS",
                  *(round(median(v[idx] for v in samples["current"][phase]) /
                          median(v[idx] for v in samples[mode][phase]), 4)
                    for phase, idx in [("build", 0), ("run", 0), ("run", 1)]))


if __name__ == "__main__":
    main()
