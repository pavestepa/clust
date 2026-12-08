#!/usr/bin/env python3
"""Emulate compiler changes by rewriting the LLVM IR emitted by `clust`.

Usage: python3 ir_variants.py <output-dir> [runs] [clust-binary]

For every .cl benchmark this builds four executables from the same emitted IR:
  base      the IR as emitted (LLVM may inline the callee),
  noinline  every Clust function marked `noinline`, which models a callee
            too large to inline or one called through a function value,
  noalias   `noinline` plus `noalias` on every pointer parameter, which is
            what COLI's exclusivity and shared-loan guarantees would let the
            emitter state,
  fault     `noinline` plus `noalias` on the hidden fault-flag pointer only.
Each .rs benchmark is built as is and with `#[inline(never)]` on its callee.
The script prints optimized-IR counts (loads, stores, allocas, vector
operations) for the hottest Clust function and medians of alternating runs.
"""
import os, pathlib, re, statistics, subprocess, sys, time

here = pathlib.Path(__file__).resolve().parent
out = pathlib.Path(sys.argv[1]).resolve()
runs = int(sys.argv[2]) if len(sys.argv) > 2 else 11
clust = sys.argv[3] if len(sys.argv) > 3 else str(here.parents[1] / "target/release/clust")
out.mkdir(parents=True, exist_ok=True)

DEFINE = re.compile(r"^define internal ([^@]*)@(clust\.f\d+)\((.*)\) \{$", re.M)

def variant(ir, name):
    if name == "base":
        return ir
    def rewrite(match):
        ret, symbol, params = match.groups()
        if name == "noalias":
            params = re.sub(r"\bptr %", "ptr noalias %", params)
        if name == "fault":
            params = params.replace("ptr %fault", "ptr noalias %fault")
        return f"define internal {ret}@{symbol}({params}) #90 {{"
    return DEFINE.sub(rewrite, ir) + "\nattributes #90 = { noinline }\n"

def counts(path):
    text = path.read_text()
    functions = re.findall(r"^define [^\n]*\n(.*?)^\}", text, re.M | re.S)
    body = max(functions, key=lambda f: f.count("\n"))
    return {
        "loads": len(re.findall(r"= load ", body)),
        "stores": len(re.findall(r"^\s*store ", body, re.M)),
        "allocas": len(re.findall(r"= alloca ", body)),
        "vector": len(re.findall(r"<\d+ x i\d+>", body)),
        "noalias": text.count("noalias"),
    }

def time_group(targets):
    for target in targets.values():
        subprocess.run([str(target)])
    times = {name: [] for name in targets}
    codes = {}
    for round in range(runs):
        order = list(targets.items())
        if round % 2:
            order.reverse()
        for name, target in order:
            start = time.perf_counter()
            codes[name] = subprocess.run([str(target)]).returncode
            times[name].append(time.perf_counter() - start)
    return {name: (statistics.median(t) * 1000, min(t) * 1000, max(t) * 1000, codes[name]) for name, t in times.items()}

groups = {}
prefix = os.environ.get("ONLY", "")
for source in sorted(here.glob(prefix + "*.cl")) + sorted(here.glob(prefix + "*.rs")):
    groups.setdefault(source.stem.split("_")[0], []).append(source)

for group, sources in groups.items():
    targets, metrics = {}, {}
    for source in sources:
        if source.suffix == ".cl":
            ir = subprocess.run([clust, "emit-llvm", str(source), "--overflow-checks=off"], check=True, capture_output=True, text=True).stdout
            for name in ["base", "noinline", "noalias", "fault"]:
                stem = f"{source.stem}.{name}"
                (out / f"{stem}.ll").write_text(variant(ir, name))
                subprocess.run(["clang", "-w", "-x", "ir", "-O3", "-S", "-emit-llvm", str(out / f"{stem}.ll"), "-o", str(out / f"{stem}.opt.ll")], check=True)
                subprocess.run(["clang", "-w", "-x", "ir", "-O3", str(out / f"{stem}.ll"), "-o", str(out / stem)], check=True)
                targets[stem], metrics[stem] = out / stem, counts(out / f"{stem}.opt.ll")
        else:
            text = source.read_text()
            for name, rust in [("base", text), ("noinline", re.sub(r"^fn (?!main)", "#[inline(never)]\nfn ", text, flags=re.M))]:
                stem = f"{source.stem}.{name}"
                (out / f"{stem}.rs").write_text(rust)
                subprocess.run(["rustc", "-C", "opt-level=3", "-C", "overflow-checks=off", f"--crate-name=bench", f"--emit=link={out / stem},llvm-ir={out / stem}.ll", str(out / f"{stem}.rs")], check=True, capture_output=True)
                targets[stem] = out / stem
                metrics[stem] = counts(out / f"{stem}.ll") if (out / f"{stem}.ll").exists() else {}
    results = time_group(targets)
    print(f"## {group}\n")
    print("| Variant | Median | Range | Exit | Loads | Stores | Allocas | Vector ops | noalias |")
    print("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    for name, (median, low, high, code) in results.items():
        m = metrics[name]
        print(f"| {name} | {median:.1f} ms | {low:.1f}–{high:.1f} | {code} | {m.get('loads','')} | {m.get('stores','')} | {m.get('allocas','')} | {m.get('vector','')} | {m.get('noalias','')} |")
    print(flush=True)
