"""Measure parent work before a linked wait against the same work after the wait.

Use a release CLI and matching runtime from 919ab32 as --baseline.
"""

import argparse
import json
import os
from pathlib import Path
import platform
import tempfile

from linked_objects import API, compare


BATCH_SITES = 64
ITERATIONS = {
    "local": 150_000,
    "compute": 150_000,
    "yield": 120_000,
    "timers": 16,
    "batch": BATCH_SITES * 2_000,
}


def program(group, immediate):
    # The only change within a pair is the position of the same join.
    sites = BATCH_SITES if group == "batch" else 1
    child_wait = "sleep_millis(4);" if group == "timers" else "yield_now();"
    parent = {
        "local": """var extra = i % 17;
    var n = 0;
    while n < 16 {
        extra = (extra * 31 + n) % 997;
        n += 1;
    }""",
        "compute": "let extra = compute(i);",
        "yield": "yield_now(); other.inc(); let extra = other.value;",
        "timers": "sleep_millis(4); let extra = i % 17;",
    }["compute" if group == "batch" else group]
    before = "var other = Counter.new(i % 17);" if group == "yield" else ""
    join = "let saved = task.join();"
    statements = [join, parent] if immediate else [parent, join]
    body = "\n    ".join(statements)
    common = API + f"""
fn compute(x: i32): i32 {{
    var v = x % 17;
    var n = 0;
    while n < 16 {{
        v = (v * 31 + n) % 997;
        n += 1;
    }}
    return v;
}}
fn inspect(h: Holder): async i32 {{
    {child_wait}
    return h.child.value;
}}
"""

    def step(name):
        return f"""
fn {name}(i: i32): async i32 {{
    var a = Counter.new(i % 113);
    let h = wrap(a);
    {before}
    let task = spawn(inspect(h));
    {body}
    a.inc();
    return saved + h.child.value + extra;
}}
"""

    names = [f"step_{index}" for index in range(sites)] if sites > 1 else ["step"]
    steps = "".join(step(name) for name in names)
    lines = []
    for index, name in enumerate(names):
        arg = f"i + {index}" if index else "i"
        lines.append(f"total += {name}({arg}) as i64;")
    calls = "\n        ".join(lines)
    return common + steps + f"""
fn main(): async i32 {{
    var total: i64 = 0;
    var i = 0;
    while i < {ITERATIONS[group]} {{
        {calls}
        i += {sites};
    }}
    println(total);
    return 0;
}}
"""


def checksum(group):
    extra = list(range(17))
    if group in ("local", "compute", "batch"):
        for n in range(16):
            extra = [(v * 31 + n) % 997 for v in extra]
    if group == "yield":
        extra = [v + 1 for v in extra]
    result = sum(2 * (i % 113) + 1 + extra[i % 17] for i in range(ITERATIONS[group]))
    return f"{result}\n".encode()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--current", type=Path, default=Path("target/release/clust"))
    parser.add_argument("--coli-only", action="store_true")
    parser.add_argument("--rounds", type=int, default=18)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("Choose at least one measured round")
    os.environ.pop("CLUST_PURO", None)
    report = {"host": platform.platform(), "coli_only": args.coli_only, "rounds": args.rounds}
    with tempfile.TemporaryDirectory(prefix="clust-parent-") as tmp:
        for group, iterations in ITERATIONS.items():
            report[group] = compare(args, Path(tmp), group, iterations, checksum(group),
                                    lambda immediate: program(group, immediate))
    args.output.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
