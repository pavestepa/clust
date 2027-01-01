"""Measure serial and overlapping linked tasks using the same operations.

Use the release CLI and matching runtime from 96272f8 as --baseline.
"""

import argparse
import itertools
import json
import os
from pathlib import Path
import platform
import subprocess
import tempfile

from linked_objects import API, compare, measure


SITES = 32
WIDE_READERS = 32
ITERATIONS = {
    "readers": 50_000,
    "wide": 200_000 // WIDE_READERS,
    "writers": 100_000,
    "fields": 100_000,
    "timers": 16,
    "batch": SITES * 1_500,
}


def program(group, serial, scale=1):
    sites = SITES if group == "batch" else 1
    wait = "sleep_millis(4);" if group == "timers" else "yield_now();"
    if group == "writers":
        setup = "var a = Counter.new(i % 113); var b = Counter.new(i % 71);"
        calls = ["update(a)", "update(b)"]
        result = "a.value + b.value"
        child = """
fn update(var c: Counter): async i32 {
    yield_now();
    c.inc();
    return c.value;
}
"""
    elif group == "fields":
        setup = "var p = Pair.new(i % 113, i % 71);"
        calls = ["update_left(p)", "update_right(p)"]
        result = "p.left + p.right"
        child = """
class Pair {
    pub left: i32
    pub right: i32
    new(a: i32, b: i32) { self.left = a; self.right = b; }
}
fn update_left(var p: Pair): async i32 {
    yield_now();
    p.left += 1;
    return p.left;
}
fn update_right(var p: Pair): async i32 {
    yield_now();
    p.right += 1;
    return p.right;
}
"""
    else:
        setup = "var a = Counter.new(i % 113); let h = wrap(a);"
        calls = ["read(h)"] * (WIDE_READERS if group == "wide" else 4)
        result = "a.value"
        child = f"""
fn read(h: Holder): async i32 {{
    {wait}
    return h.child.value;
}}
"""
    # Keep both the publication order and the wait order fixed. Only the
    # position of each wait relative to later publications changes.
    starts = [f"let t{k} = spawn({call});" for k, call in enumerate(calls)]
    waits = [f"let r{k} = t{k}.join();" for k in range(len(calls))]
    lines = [line for pair in zip(starts, waits) for line in pair] if serial else starts + waits
    body = "\n    ".join(lines)
    results = " + ".join(f"r{k}" for k in range(len(calls)))

    def step(name):
        return f"""
fn {name}(i: i32): async i32 {{
    {setup}
    {body}
    return {results} + {result};
}}
"""

    names = [f"step_{index}" for index in range(sites)]
    steps = "".join(step(name) for name in names)
    calls = "\n        ".join(f"total += {name}(i + {k}) as i64;" for k, name in enumerate(names))
    return API + child + steps + f"""
fn main(): async i32 {{
    var total: i64 = 0;
    var i = 0;
    while i < {ITERATIONS[group] * scale} {{
        {calls}
        i += {sites};
    }}
    println(total);
    return 0;
}}
"""


def checksum(group, scale=1):
    count = ITERATIONS[group] * scale
    if group in ("writers", "fields"):
        total = sum(2 * (i % 113 + i % 71 + 2) for i in range(count))
    else:
        readers = WIDE_READERS if group == "wide" else 4
        total = sum((readers + 1) * (i % 113) for i in range(count))
    return f"{total}\n".encode()


def compare_builds(args, directory, group):
    """Audit the common input and time full release builds of the larger one."""
    flags = ["--release"] + (["--coli-only"] if args.coli_only else [])
    serial = directory / f"{group}_control.cl"
    overlap = directory / f"{group}_linked.cl"
    baseline = subprocess.run([args.baseline, "check", overlap, *flags], capture_output=True)
    if not baseline.returncode or b"error[E0950]" not in baseline.stderr:
        raise ValueError(f"{group} expected E0950 from the baseline, got {baseline.stderr!r}")

    def emit(compiler):
        return subprocess.check_output([compiler, "emit-llvm", serial, *flags])

    audit = {"baseline_overlap_error": "E0950",
             "serial_ir_identical": emit(args.baseline) == emit(args.current)}
    if group != "batch" or not args.build_rounds:
        return audit

    variants = {"prior": (args.baseline, serial), "control": (args.current, serial),
                "linked": (args.current, overlap)}
    orders = list(itertools.permutations(variants))
    samples = {key: [] for key in variants}
    binary = directory / "batch_build"
    expected = checksum(group, args.scale)
    for i in range(-1, args.build_rounds):
        for key in orders[i % len(orders)]:
            compiler, source = variants[key]
            binary.unlink(missing_ok=True)
            command = [compiler, "build", source, *flags, "-o", binary]
            elapsed, _ = measure(command, subprocess.DEVNULL)
            if subprocess.check_output([binary]) != expected:
                raise ValueError(f"{key} full build produced an incorrect result")
            if i >= 0:
                samples[key].append(elapsed)
    audit["build_ms"] = samples
    return audit


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--current", type=Path, default=Path("target/release/clust"))
    parser.add_argument("--coli-only", action="store_true")
    parser.add_argument("--rounds", type=int, default=18)
    parser.add_argument("--groups", nargs="+", choices=ITERATIONS, default=list(ITERATIONS))
    parser.add_argument("--scale", type=int, default=1, help="Multiply each group's iteration count")
    parser.add_argument("--build-rounds", type=int, default=6,
                        help="Full batch builds per variant, use 0 to skip them")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("Choose at least one measured round")
    if args.scale < 1 or any(ITERATIONS[g] * args.scale > 2**31 - 1 for g in args.groups):
        parser.error("Scaled loop counts must be positive i32 values")
    if args.build_rounds < 0:
        parser.error("Build rounds must be nonnegative")
    os.environ.pop("CLUST_PURO", None)
    report = {"host": platform.platform(), "coli_only": args.coli_only, "rounds": args.rounds}
    with tempfile.TemporaryDirectory(prefix="clust-siblings-") as tmp:
        for group in args.groups:
            iterations = ITERATIONS[group] * args.scale
            report[group] = compare(args, Path(tmp), group, iterations, checksum(group, args.scale),
                                    lambda serial: program(group, serial, args.scale))
            report[group].update(compare_builds(args, Path(tmp), group))
    args.output.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
