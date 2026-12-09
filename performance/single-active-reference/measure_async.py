#!/usr/bin/env python3
"""Build and time the task benchmarks in `async/`.

Usage: python3 measure_async.py <output-dir> [runs] [clust-binary]

Clust programs build with `clust build --release --overflow-checks=off`
(async programs use the Rust fallback) under each exclusivity mode that
accepts them; the Rust program uses four threads. Prints median time,
range, exit code, peak RSS, binary size and build time.
"""
import os, pathlib, re, statistics, subprocess, sys, time

here = pathlib.Path(__file__).resolve().parent / "async"
out = pathlib.Path(sys.argv[1]).resolve()
runs = int(sys.argv[2]) if len(sys.argv) > 2 else 7
clust = sys.argv[3] if len(sys.argv) > 3 else str(here.parents[2] / "target/release/clust")
out.mkdir(parents=True, exist_ok=True)

targets = {}
for source in sorted(here.glob("*.cl")):
    for mode in (["check", "nocheck"] if "_direct" in source.stem else ["current"]):
        env = dict(os.environ)
        env.pop("CLUST_EXCLUSIVITY", None)
        if mode != "current":
            env["CLUST_EXCLUSIVITY"] = mode
        target = out / f"{source.stem}.{mode}"
        start = time.perf_counter()
        subprocess.run([clust, "build", str(source), "--release", "--overflow-checks=off", "-o", str(target)], check=True, capture_output=True, env=env)
        targets[target.name] = (target, time.perf_counter() - start)
for source in sorted(here.glob("*.rs")):
    target = out / f"{source.stem}.rust"
    start = time.perf_counter()
    subprocess.run(["rustc", "-C", "opt-level=3", "-C", "overflow-checks=off", str(source), "-o", str(target)], check=True, capture_output=True)
    targets[target.name] = (target, time.perf_counter() - start)

times = {name: [] for name in targets}
codes = {}
for target, _ in targets.values():
    subprocess.run([str(target)])
for round in range(runs):
    order = list(targets.items())
    if round % 2:
        order.reverse()
    for name, (target, _) in order:
        start = time.perf_counter()
        codes[name] = subprocess.run([str(target)]).returncode
        times[name].append(time.perf_counter() - start)
print("| Program | Median | Range | Exit | Peak RSS | Size | Build |")
print("| --- | ---: | ---: | ---: | ---: | ---: | ---: |")
for name, (target, seconds) in targets.items():
    result = subprocess.run(["/usr/bin/time", "-l", str(target)], capture_output=True, text=True)
    rss = int(re.search(r"(\d+)\s+maximum resident set size", result.stderr)[1])
    t = times[name]
    print(f"| {name} | {statistics.median(t)*1000:.1f} ms | {min(t)*1000:.1f}–{max(t)*1000:.1f} | {codes[name]} | {rss/1024:.0f} KiB | {target.stat().st_size:,} B | {seconds*1000:.0f} ms |")
