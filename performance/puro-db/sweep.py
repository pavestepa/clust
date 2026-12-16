"""Check the database comparison on several inputs in one interleaved session."""
import argparse
import json
from pathlib import Path
import random
from statistics import median
import tempfile

from measure_db import (ENV, FLAGS, HERE, OUT, SEEDS, command, graph,
                        measure, paired, reference, sha)


def compare(work, baseline, rounds):
    result = graph.prepare(work, baseline)
    cl, rs = HERE / "database.cl", HERE / "database.rs"
    result.update(cl=sha(cl), rs=sha(rs), rounds=rounds, shuffle=6589)
    tools = {"before": work / "stock", "current": work / "prototype", "rust": None}
    for mode, compiler in tools.items():
        dest = work / f"db-{mode}"
        if mode == "rust":
            command([*graph.RUST, rs, "-o", dest], env=ENV)
        else:
            command([compiler, "build", cl, *FLAGS, "-o", dest],
                    env=dict(ENV, CLUST_RUSTC="/missing", CLUST_CARGO="/missing",
                             CLUST_PURO="optimize", CLUST_RUNTIME_LIB=str(work / "libclust_runtime.a")))
    answers = {k: reference("database", k) for k in SEEDS}
    samples = {k: {mode: [] for mode in tools} for k in SEEDS}
    rng = random.Random(result["shuffle"])
    orders = {k: list(tools) for k in SEEDS}
    for i in range(rounds + 1):
        inputs = list(SEEDS)
        rng.shuffle(inputs)
        for k in inputs:
            order = orders[k]
            if i and (i-1) % len(tools) == 0:
                rng.shuffle(order)
            for pos, mode in enumerate(order):
                value = measure([work / f"db-{mode}"], ENV, bytes([k]), answers[k])
                if i:
                    samples[k][mode].append([*value, pos])
            order.append(order.pop(0))
    result.pop("input")
    return dict(result, samples=samples, answers={k: v.decode() for k, v in answers.items()})


def report(result):
    print("seed    old ms    PURO ms   Rust ms    paired Rust / PURO and 95% interval")
    for seed, row in result["samples"].items():
        times = [median(x[0] for x in row[m]) for m in ("before", "current", "rust")]
        ratios = paired(row["rust"], row["current"])
        print(f"{seed:>4}", *(f"{v:9.3f}" for v in times), *(f"{r:8.3f}" for r in ratios))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--rounds", type=int, default=24)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    if args.report:
        report(json.loads(args.report.read_text()))
    else:
        if args.rounds < 1:
            parser.error("rounds must be positive")
        OUT.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=OUT) as directory:
            data = compare(Path(directory), args.baseline, args.rounds)
        (OUT / "sweep.json").write_text(json.dumps(data, indent=2) + "\n")
        report(data)
