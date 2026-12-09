#!/usr/bin/env python3
"""Build and time the single-active-reference benchmarks.

Usage: python3 measure.py <output-dir> [runs] [clust-binary]

Each Clust program is compiled to LLVM IR under the exclusivity modes that
accept it (`CLUST_EXCLUSIVITY` unset, `check`, `nocheck`) and built with
clang at -O3, at -O3 with every Clust function marked `noinline`, and at
-O0. Each Rust program is built at opt-level 3, at opt-level 3 with
`#[inline(never)]` on its helpers, and at opt-level 0. Within a group the
executables run in alternating order: one warmup, then `runs` timed rounds.
Prints median time, range, exit code, peak RSS, binary size, compile time
and IR counts of the hottest function.
"""
import os, pathlib, re, statistics, subprocess, sys, time

here = pathlib.Path(__file__).resolve().parent
out = pathlib.Path(sys.argv[1]).resolve()
runs = int(sys.argv[2]) if len(sys.argv) > 2 else 7
clust = sys.argv[3] if len(sys.argv) > 3 else str(here.parents[1] / "target/release/clust")
only = os.environ.get("ONLY", "")
out.mkdir(parents=True, exist_ok=True)

DEFINE = re.compile(r"^define internal ([^@]*)@(clust\.f\d+)\((.*)\) \{$", re.M)

def noinline(ir):
    return DEFINE.sub(lambda m: f"define internal {m[1]}@{m[2]}({m[3]}) #90 {{", ir) + "\nattributes #90 = { noinline }\n"

def counts(text):
    functions = re.findall(r"^define [^\n]*\n(.*?)^\}", text, re.M | re.S)
    if not functions:
        return {}
    body = max(functions, key=lambda f: f.count("\n"))
    return {
        "loads": len(re.findall(r"= load ", body)),
        "stores": len(re.findall(r"^\s*store ", body, re.M)),
        "vector": len(re.findall(r"<\d+ x i\d+>", body)),
        "noalias": len(re.findall(r"^define [^\n]*noalias", text, re.M)),
    }

def modes(source):
    if "_direct" in source.stem:
        return ["check", "nocheck"]
    if "_flag" in source.stem:
        return ["nocheck"]
    return ["current"]

def build_clust(source, mode):
    env = dict(os.environ)
    env.pop("CLUST_EXCLUSIVITY", None)
    if mode != "current":
        env["CLUST_EXCLUSIVITY"] = mode
    start = time.perf_counter()
    ir = subprocess.run([clust, "emit-llvm", str(source), "--overflow-checks=off"], check=True, capture_output=True, text=True, env=env).stdout
    front = time.perf_counter() - start
    built = {}
    for variant, text, level in [("O3", ir, "-O3"), ("O3-noinline", noinline(ir), "-O3"), ("O0", ir, "-O0")]:
        stem = f"{source.stem}.{mode}.{variant}"
        (out / f"{stem}.ll").write_text(text)
        start = time.perf_counter()
        subprocess.run(["clang", "-w", "-x", "ir", level, str(out / f"{stem}.ll"), "-o", str(out / stem)], check=True)
        seconds = front + time.perf_counter() - start
        subprocess.run(["clang", "-w", "-x", "ir", level, "-S", "-emit-llvm", str(out / f"{stem}.ll"), "-o", str(out / f"{stem}.opt.ll")], check=True)
        built[stem] = (out / stem, seconds, counts((out / f"{stem}.opt.ll").read_text()))
    return built

def build_rust(source):
    text = source.read_text()
    built = {}
    for variant, rust, level in [("O3", text, "3"), ("O3-noinline", text.replace("#[inline]\n", "#[inline(never)]\n"), "3"), ("O0", text, "0")]:
        stem = f"{source.stem}.rust.{variant}"
        (out / f"{stem}.rs").write_text(rust)
        start = time.perf_counter()
        subprocess.run(["rustc", "-C", f"opt-level={level}", "-C", "overflow-checks=off", "--crate-name=bench",
                        f"--emit=link={out / stem},llvm-ir={out / stem}.ll", str(out / f"{stem}.rs")], check=True, capture_output=True)
        built[stem] = (out / stem, time.perf_counter() - start, counts((out / f"{stem}.ll").read_text()))
    return built

def peak_rss(target):
    result = subprocess.run(["/usr/bin/time", "-l", str(target)], capture_output=True, text=True)
    match = re.search(r"(\d+)\s+maximum resident set size", result.stderr)
    return int(match[1]) if match else 0

groups = {}
for source in sorted(here.glob(only + "*.cl")) + sorted(here.glob(only + "*.rs")):
    groups.setdefault(source.stem.split("_")[0], []).append(source)

for group, sources in groups.items():
    built = {}
    for source in sources:
        if source.suffix == ".cl":
            for mode in modes(source):
                built.update(build_clust(source, mode))
        else:
            built.update(build_rust(source))
    for variant in ["O3", "O3-noinline", "O0"]:
        targets = {name: value for name, value in built.items() if name.endswith("." + variant)}
        times = {name: [] for name in targets}
        codes = {}
        for target, _, _ in targets.values():
            subprocess.run([str(target)])
        for round in range(runs):
            order = list(targets.items())
            if round % 2:
                order.reverse()
            for name, (target, _, _) in order:
                start = time.perf_counter()
                codes[name] = subprocess.run([str(target)]).returncode
                times[name].append(time.perf_counter() - start)
        print(f"## {group} {variant}\n")
        print("| Program | Median | Range | Exit | Peak RSS | Size | Build | Loads | Stores | Vector ops | noalias defs |")
        print("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
        for name, (target, seconds, m) in targets.items():
            t = times[name]
            print(f"| {name.rsplit('.', 1)[0]} | {statistics.median(t)*1000:.1f} ms | {min(t)*1000:.1f}–{max(t)*1000:.1f} | {codes[name]} | {peak_rss(target)/1024:.0f} KiB | {target.stat().st_size:,} B | {seconds*1000:.0f} ms | {m.get('loads','')} | {m.get('stores','')} | {m.get('vector','')} | {m.get('noalias','')} |")
        print(flush=True)
