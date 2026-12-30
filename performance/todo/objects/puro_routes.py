"""Measure request classes on a separate transport with two clock reads per reply."""
import argparse
import json
from pathlib import Path
from statistics import median
import subprocess as sp

import batch

ROUTES = ("create", "get", "flag", "rename", "delete", "list")
COUNTS = (4096, 4352, 4096, 4096, 4096, 256)
BASE = batch.bench.ROOT / "target/todo-puro"


def run(paths, directory, rounds=36):
    directory.mkdir(exist_ok=True, parents=True)
    ref = json.loads((BASE / "m6/results.json").read_text())["batch"]
    payload = (BASE / "m6/batch/input.http").read_bytes()
    assert batch.digest(payload) == ref["input_sha256"]
    report = dict(routes=dict(zip(ROUTES, COUNTS)), rounds=rounds, samples=[], files={},
                  input_sha256=ref["input_sha256"], response_sha256=ref["response_sha256"])
    names = list(paths)
    assert rounds % len(names) == 0
    for name, path in paths.items():
        report["files"][name] = batch.digest(path.read_bytes())
        sp.run([*batch.bench.CLANG, path, batch.HERE / "route_probe.c", "-o", directory / name], check=True)
    for i in range(rounds + 1):
        p = i % len(names)
        for name in names[p:] + names[:p]:
            proc = sp.run([directory / name], env=batch.ENV, input=payload, capture_output=True, check=True)
            assert batch.digest(proc.stdout) == report["response_sha256"]
            values = [tuple(map(int, row.split())) for row in proc.stderr.splitlines()]
            assert tuple(v[0] for v in values) == COUNTS, values
            if i:
                report["samples"].append(dict(mode=name, round=i, ns=dict(zip(ROUTES, (v[1] for v in values)))))
    (directory / "routes.json").write_text(json.dumps(report, indent=2) + "\n")
    for mode in names:
        rows = [r["ns"] for r in report["samples"] if r["mode"] == mode]
        print(mode, *(round(median(r[k] for r in rows)/1000, 1) for k in ROUTES),
              "total us", round(median(sum(r.values()) for r in rows)/1000, 1), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stages", type=int, nargs="+", default=[6])
    parser.add_argument("--rounds", type=int, default=36)
    args = parser.parse_args()
    files = {"flat": BASE / "m6/batch/flat.ll"}
    for stage in args.stages:
        files[f"m{stage}"] = BASE / f"m{stage}/batch/candidate.ll"
    last = max(args.stages)
    if last >= 7:
        files["flat_current"] = BASE / f"m{last}/batch/flat_current.ll"
    run(files, BASE / "routes", args.rounds)
