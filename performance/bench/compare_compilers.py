"""Compare two native Clust compilers and save paired wall times in milliseconds."""
import argparse
import csv
import os
from pathlib import Path
import statistics
import subprocess
import tempfile
import time

BENCH = Path(__file__).resolve().parent
CASES = ("array_axpy", "runtime_dot", "vec_reuse", "fib", "array_sum")


def compare(before, after, output):
    binaries = (("before", before), ("after", after))
    env = dict(os.environ, CLUST_RUSTC="/missing", CLUST_CARGO="/missing")
    env.pop("CLUST_COMPILER_TIMINGS", None)
    for source in sorted(BENCH.glob("*.cl")):
        for mode in ("on", "off"):
            ir = [
                subprocess.check_output(
                    [exe, "emit-llvm", source, "--release", f"--overflow-checks={mode}"],
                    env=env,
                )
                for _, exe in binaries
            ]
            if ir[0] != ir[1]:
                raise RuntimeError(f"LLVM IR differs for {source.name} with checks {mode}")

    with tempfile.TemporaryDirectory() as tmp, output.open("x", newline="") as stream:
        writer = csv.writer(stream, lineterminator="\n")
        writer.writerow(["case", "mode", "round", "compiler", "ms"])
        for case in CASES:
            for mode in ("check", "emit-llvm", "build"):
                samples = {name: [] for name, _ in binaries}
                for i in range(9):
                    for name, exe in (binaries if i % 2 else reversed(binaries)):
                        args = [exe, mode, BENCH / f"{case}.cl", "--release", "--overflow-checks=off"]
                        if mode == "build":
                            args.extend(["-o", Path(tmp) / f"{case}-{i}-{name}"])
                        start = time.perf_counter_ns()
                        subprocess.run(args, check=True, stdout=subprocess.DEVNULL, env=env)
                        ms = (time.perf_counter_ns() - start) / 1e6
                        writer.writerow([case, mode, i, name, ms])
                        if i:
                            samples[name].append(ms)
                print(case, mode, *(round(statistics.median(v), 2) for v in samples.values()), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("output", type=Path)
    options = parser.parse_args()
    compare(options.before.resolve(), options.after.resolve(), options.output)
