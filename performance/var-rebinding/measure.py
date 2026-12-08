#!/usr/bin/env python3
"""Build and time the var-rebinding benchmarks.

Usage: python3 measure.py <output-dir> [runs] [clust-binary]
Builds every .cl file with the LLVM backend (Rust fallback disabled) and
every .rs file with rustc, both at -O3 with overflow checks off. Each group
runs one warmup, then `runs` rounds in which the order of the group's
executables alternates. Prints medians, ranges, exit codes and sizes.
"""
import os, pathlib, statistics, subprocess, sys, time

here = pathlib.Path(__file__).resolve().parent
out = pathlib.Path(sys.argv[1]).resolve()
runs = int(sys.argv[2]) if len(sys.argv) > 2 else 11
clust = sys.argv[3] if len(sys.argv) > 3 else str(here.parents[1] / "target/release/clust")
out.mkdir(parents=True, exist_ok=True)
env = dict(os.environ, CLUST_RUSTC=str(out / "missing-rustc"))

def build(source):
    target = out / source.stem
    start = time.perf_counter()
    if source.suffix == ".cl":
        command = [clust, "build", str(source), "--release", "--overflow-checks=off", "-o", str(target)]
    else:
        command = ["rustc", "-C", "opt-level=3", "-C", "overflow-checks=off", str(source), "-o", str(target)]
    subprocess.run(command, check=True, env=env, capture_output=True)
    return target, time.perf_counter() - start

groups = {}
for source in sorted(here.glob("*.cl")) + sorted(here.glob("*.rs")):
    groups.setdefault(source.stem.split("_")[0], []).append(source)

for group, sources in groups.items():
    built = {s.name: build(s) for s in sources}
    times = {name: [] for name in built}
    codes = {}
    for name, (target, _) in built.items():
        subprocess.run([str(target)])
    for round in range(runs):
        order = list(built.items())
        if round % 2:
            order.reverse()
        for name, (target, _) in order:
            start = time.perf_counter()
            codes[name] = subprocess.run([str(target)]).returncode
            times[name].append(time.perf_counter() - start)
    print(f"## {group}")
    print("| Program | Median | Range | Exit | Size | Build |")
    print("| --- | ---: | ---: | ---: | ---: | ---: |")
    for name, (target, seconds) in built.items():
        t = times[name]
        print(f"| {name} | {statistics.median(t)*1000:.1f} ms | {min(t)*1000:.1f}–{max(t)*1000:.1f} ms | {codes[name]} | {target.stat().st_size:,} B | {seconds*1000:.0f} ms |")
    print()
