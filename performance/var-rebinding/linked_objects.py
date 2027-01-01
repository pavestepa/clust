"""Measure equivalent Clust workloads before and after the scoped COLI changes.

Run from the checkout root. Keep the matching runtime archive beside each CLI.
Use an earlier release built from c3b7bc6 as --baseline.
"""

import argparse
import json
import math
import os
from pathlib import Path
import platform
import statistics
import subprocess
import tempfile
import time


API = """
class Counter {
    pub value: i32
    new(value: i32) { self.value = value; }
    pub fn inc(var self) { self.value += 1; }
}
class Holder {
    pub child: Counter
    new(child: Counter) { self.child = child; }
}
fn wrap(c: Counter): Holder { return Holder.new(c); }
"""

SETTER = """
fn record(var h: Holder, c: Counter, flag: bool, var n: i32) {
    n += 1;
    if flag {
        n += 2;
        h.child = c;
        n += 4;
    } else { n += 8; }
    n += 16;
}
"""

WORKER = """
fn consume(h: Holder): async i32 {
    yield_now();
    return h.child.value;
}
"""

SCOPE_CONTROL = """
    if flag {
        var b = Counter.new(i % 71);
        b.inc();
        return b.value + h.child.value;
    }
"""
SCOPE = """
    if flag { a = Counter.new(i % 71); }
"""
SETTER_CONTROL = """
    n += 1;
    if flag {
        n += 2;
        h.child = a;
        n += 4;
    } else { n += 8; }
    n += 16;
"""

ITERATIONS = {"scope": 30_000_000, "setter": 20_000_000, "task": 200_000}


def program(group, control, wide_sum=False):
    effect = "async " if group == "task" else ""
    extra = {"scope": "", "setter": SETTER, "task": WORKER}[group]
    if group == "scope":
        body = "let h = wrap(a);" + (SCOPE_CONTROL if control else SCOPE)
        body += "a.inc(); return a.value + h.child.value;"
    elif group == "setter":
        body = "var h = Holder.new(Counter.new(2)); var n = i % 3;"
        body += SETTER_CONTROL if control else "record(h, a, flag, n);"
        body += "a.inc(); return n + h.child.value + a.value;"
    else:
        body = "let h = wrap(a); let t = spawn(consume(h)); let value = t.join();"
        # The old compiler must compute the increment from the returned scalar.
        body += "return value + value + 1;" if control else "a.inc(); return value + a.value;"
    if wide_sum:
        initial = "var total: i64 = 0;"
        update = "total += step(i) as i64;"
        result = "total % 100000007"
    else:
        initial = "var total = 0;"
        update = "total = (total + step(i)) % 100000007;"
        result = "total"
    return API + extra + f"""
fn step(i: i32): {effect}i32 {{
    var a = Counter.new(i % 113);
    let flag = i % 2 == 0;
    {body}
}}
fn main(): {effect}i32 {{
    var i = 0;
    {initial}
    while i < {ITERATIONS[group]} {{
        {update}
        i += 1;
    }}
    println({result});
    return 0;
}}
"""


def checksum(group):
    def step(i):
        value = i % 113
        if group == "scope":
            return value + i % 71 + 1 if i % 2 == 0 else 2 * (value + 1)
        if group == "setter":
            return i % 3 + (23 + 2 * (value + 1) if i % 2 == 0 else 28 + value)
        return 2 * value + 1

    period = math.lcm(113, 71, 3, 2)
    repetitions, tail = divmod(ITERATIONS[group], period)
    total = repetitions * sum(map(step, range(period))) + sum(map(step, range(tail)))
    return f"{total % 100000007}\n".encode()


def measure(command, output, expected=None):
    start = time.perf_counter_ns()
    child = subprocess.Popen(command, stdout=output)
    _, status, usage = os.wait4(child.pid, 0)
    elapsed = (time.perf_counter_ns() - start) / 1e6
    child.returncode = os.waitstatus_to_exitcode(status)
    if child.returncode:
        raise subprocess.CalledProcessError(child.returncode, command)
    if expected is not None:
        output.seek(0)
        actual = output.read()
        if actual != expected:
            raise ValueError(f"{command} produced {actual!r}, expected {expected!r}")
        output.seek(0)
        output.truncate()
    rss = usage.ru_maxrss / (1024**2 if platform.system() == "Darwin" else 1024)
    return elapsed, rss


def benchmark(args, directory, group):
    return compare(args, directory, group, ITERATIONS[group], checksum(group),
                   lambda control: program(group, control, args.wide_sum))


def compare(args, directory, group, iterations, expected, source):
    """Measure the same control on both compilers and the new form on the current one."""
    variants = [
        ("prior", args.baseline, True),
        ("control", args.current, True),
        ("linked", args.current, False),
    ]
    flags = ["--release"] + (["--coli-only"] if args.coli_only else [])
    samples = {}
    commands = {}
    for label, compiler, control in variants:
        path = directory / (group + ("_control.cl" if control else "_linked.cl"))
        path.write_text(source(control), encoding="utf-8")
        binary = directory / f"{group}_{label}"
        subprocess.run([compiler, "build", path, *flags, "-o", binary], check=True)
        commands[label] = ([compiler, "emit-llvm", path, *flags], [binary])
        samples[label] = {"emit_ms": [], "emit_mib": [], "run_ms": [], "run_mib": []}

    # Rotate first position and reverse the order to balance thermal drift.
    with tempfile.TemporaryFile() as output:
        for i in range(-2, args.rounds):
            order = list(commands)
            order = order[i % 3:] + order[:i % 3]
            if i % 2:
                order.reverse()
            for phase in ("emit", "run"):
                for label in order:
                    emit, run = commands[label]
                    if phase == "emit":
                        duration, rss = measure(emit, subprocess.DEVNULL)
                    else:
                        duration, rss = measure(run, output, expected)
                    if i >= 0:
                        samples[label][phase + "_ms"].append(duration)
                        samples[label][phase + "_mib"].append(rss)
    for label, fields in samples.items():
        medians = {k: round(statistics.median(v), 3) for k, v in fields.items()}
        print(group, label, medians, flush=True)
    return {"iterations": iterations, "checksum": int(expected), "samples": samples}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--current", type=Path, default=Path("target/release/clust"))
    parser.add_argument("--coli-only", action="store_true")
    parser.add_argument("--wide-sum", action="store_true",
                        help="Accumulate in i64 and compute the remainder only after the loop")
    parser.add_argument("--rounds", type=int, default=18)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("Choose at least one measured round")
    os.environ.pop("CLUST_PURO", None)
    with tempfile.TemporaryDirectory(prefix="clust-linked-") as tmp:
        report = {"host": platform.platform(), "coli_only": args.coli_only, "rounds": args.rounds}
        report["wide_sum"] = args.wide_sum
        for group in ITERATIONS:
            report[group] = benchmark(args, Path(tmp), group)
        args.output.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
