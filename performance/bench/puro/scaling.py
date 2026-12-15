"""Measure standalone Clust IR emission while growing the declaration table."""
import argparse
import json
from pathlib import Path
from statistics import median
import subprocess as sp
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "logquery"))
from measure import CLUST, ENV, ROOT, digest, rotate
from phases import timings


def program(n):
    bodies = [f"fn inc{i}(n:i32):i32 {{return n+1;}}" for i in range(n)]
    calls = [f"    value=inc{i}(value);" for i in range(n)]
    return "\n".join(bodies + ["fn main():i32 {", "    var value=0;"] + calls
                     + ["    println(value);", "    return 0;", "}"]) + "\n"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--before", type=Path)
    parser.add_argument("--intermediate", type=Path)
    args = parser.parse_args()
    tools = {key: value.resolve() for key, value in
             [("before", args.before), ("intermediate", args.intermediate), ("puro", CLUST)]
             if value is not None}
    work = ROOT / "target/parity/scaling"
    work.mkdir(parents=True, exist_ok=True)
    env = dict(ENV, CLUST_PURO="optimize", CLUST_COMPILER_TIMINGS="1")
    report = dict(compilers={k: digest(v) for k, v in tools.items()}, cases={})
    for n in (16, 128, 512):
        source = work / f"declarations{n}.cl"
        source.write_text(program(n))
        samples = {k: [] for k in tools}
        ir = work / f"declarations{n}.ll"
        for i in range(10):
            for mode in rotate(list(tools), i):
                start = time.perf_counter_ns()
                result = sp.run([tools[mode], "emit-llvm", source, "--release", "--overflow-checks=on"],
                                env=env, capture_output=True, check=True)
                elapsed = (time.perf_counter_ns() - start) / 1e6
                if i == 0 and mode == next(iter(tools)):
                    ir.write_bytes(result.stdout)
                if ir.read_bytes() != result.stdout:
                    raise ValueError(f"Different IR for {mode} at {n} functions")
                if i:
                    samples[mode].append(dict(emit_ms=round(elapsed, 4), timers_ms=timings(result.stderr)))
        binary = work / f"declarations{n}"
        sp.run(["clang", "-O3", "-Wno-override-module", ir, "-o", binary], check=True)
        if sp.check_output([binary]) != f"{n}\n".encode():
            raise ValueError("Unexpected result")
        report["cases"][n] = dict(source_sha256=digest(source), ir_sha256=digest(ir), samples=samples)
        print(n, {k: median(s["emit_ms"] for s in rows) for k, rows in samples.items()}, flush=True)
        (work / "scaling.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
