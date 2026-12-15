"""Checked end-to-end comparisons with optional archived Clust compilers."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
from statistics import median
import subprocess as sp
import sys
import time

from oracles import CASES, oracle

HERE = Path(__file__).resolve().parent
LOGS = HERE.parent / "logquery"
sys.path.insert(0, str(LOGS))
from measure import CLUST, ENV, ROOT, corpus, digest, measure, reference, rotate, stress
from phases import timings

WORK = ROOT / "target/parity/suite"
FLAGS = ["--release", "--overflow-checks=on"]
RUST = ["rustc", "--edition=2021", "-C", "opt-level=3", "-C", "overflow-checks=on"]
CLANG = ["clang", "-O3", "-Wno-override-module", "-x", "ir"]


def sha(data):
    return hashlib.sha256(data).hexdigest()


def sources():
    files = []
    for folder in ["compiler", "cli/src", "core", "performance/parity", "performance/logquery"]:
        files.extend(p for p in (ROOT / folder).rglob("*")
                     if p.suffix in (".rs", ".cl", ".ll", ".py", ".c", ".toml"))
    return sha("".join(f"{p.relative_to(ROOT)} {digest(p)}\n" for p in sorted(files)).encode())


def check(binary, data, expected):
    value = sp.check_output([binary], input=data, timeout=30)
    if value != expected:
        raise ValueError((binary, len(data), expected[:100], value[:100]))


def inputs(name):
    if name == "logquery":
        path = WORK / "events.tsv"
        corpus(path, 400000)
        data = path.read_bytes()
        edges = [(s, reference(s, False)) for s in stress()]
        # Only the generated 503 records newly exceed the edited upper bound.
        edited = reference(re.sub(rb"(?m)^([a-z]{3})\t503\t", rb"\g<1>\t999\t", data), False)
        return path, reference(data, False), edges, edited, ("599", "502")
    path = WORK / "selector"
    path.write_bytes(bytes([2]))
    edges = [(bytes([i]), oracle(name, i)) for i in range(2)]
    _, sizes, new = CASES[name]
    return path, oracle(name, 2), edges, oracle(name, 3), (str(sizes[2]), str(new))


def analyze(compiler, env, source, output, data, expected):
    result = sp.run([compiler, "emit-llvm", source, *FLAGS],
                    env=dict(env, CLUST_PURO_EXPLAIN="1"), capture_output=True, check=True)
    diagnostics = result.stderr.decode()
    if "fallback" in diagnostics or "rejected physical" in diagnostics:
        raise ValueError(diagnostics[-1500:])
    ir = result.stdout
    output.with_suffix(".ll").write_bytes(ir)
    if env["CLUST_PURO"] == "off":
        analyzed = sp.check_output([compiler, "emit-llvm", source, *FLAGS],
                                   env=dict(env, CLUST_PURO="analyze"))
        if analyzed != ir:
            raise ValueError("Analysis changed baseline LLVM")
    optimized = sp.check_output([*CLANG, "-S", "-emit-llvm", "-", "-o", "-"], input=ir)
    output.with_suffix(".optimized.ll").write_bytes(optimized)
    counts = None
    if b"@malloc(" not in ir and b"@calloc(" not in ir:
        probe = output.with_suffix(".probe")
        instrumented = ir.replace(b"@realloc(", b"@probe_realloc(").replace(b"@free(", b"@probe_free(")
        sp.run([*CLANG, "-", "-x", "c", LOGS / "probe.c", "-o", probe],
               input=instrumented, check=True)
        measured = sp.run([probe], input=data, capture_output=True, check=True)
        counts = list(map(int, measured.stderr.split()))
        if measured.stdout != expected or len(counts) != 4 or counts[-1]:
            raise ValueError((probe, counts))
    return dict(ir_sha256=sha(ir), vector_probe=counts,
                inline=[s for s in diagnostics.splitlines() if "inline=" in s],
                plans=[s for s in diagnostics.splitlines() if "benefit=" in s or "verified byte" in s],
                vector_sum=b"@llvm.vector.reduce.add" in optimized,
                variable_udiv32=len(re.findall(rb"udiv i32 %[^,]+, %", optimized)))


def suite(name, args, compilers):
    data_path, expected, edges, edited, edit = inputs(name)
    if expected == edited:
        raise ValueError("Edit must change the answer")
    data = data_path.read_bytes()
    source = LOGS / "main" if name == "logquery" else HERE / name
    modes = [*compilers, "rust"]
    if name in ("radix", "logquery"):
        modes.append("rust_inline")
    variants = {}
    jobs = {}
    for mode in modes:
        rust = mode.startswith("rust")
        ext = ".rs" if rust else ".cl"
        path = WORK / (name + ("_inline" if mode == "rust_inline" else "") + ext)
        original = source.with_suffix(ext).read_text()
        if mode == "rust_inline":
            method = "pass" if name == "radix" else "decimal"
            original = original.replace(f"fn {method}(", f"#[inline(always)]\nfn {method}(")
        path.write_text(original)
        binary = WORK / (name + "-" + mode)
        env = dict(ENV, CLUST_PURO="off" if mode == "off" else "optimize")
        command = ([*RUST, path] if rust else [compilers[mode], "build", path, *FLAGS])
        jobs[mode] = (command + ["-o", binary], env, binary, path, original)
        item = variants[mode] = dict(build=[], edit=[], run=[], source_sha256=digest(path))
        if not rust:
            item.update(analyze(compilers[mode], env, path, binary, data, expected))
    if name == "sieve" and not any("byte count" in s for s in variants["puro"]["plans"]):
        raise ValueError("Missing byte count plan")
    if name == "logquery" and not any("forwarding readonly" in s for s in variants["puro"]["inline"]):
        raise ValueError("Missing forwarding site")
    if name in ("radix", "histogram") and not any(
            "bounded stack" in line for line in variants["puro"]["plans"]):
        raise ValueError("Missing stack bound")
    if name in ("logquery", "radix") and not any(
            key in line and "inline=true" in line for line in variants["puro"]["inline"]
            for key in ("::pass:", "::decimal:")):
        raise ValueError("Missing arithmetic specialization")
    for i in range(args.builds + 1):
        for mode in rotate(modes, i):
            cmd, env, binary, path, original = jobs[mode]
            binary.unlink(missing_ok=True)
            path.write_text(original)
            build = measure(cmd, env, os.devnull, WORK / "build.txt")
            path.write_text(original.replace(*edit))
            rebuild = measure(cmd, env, os.devnull, WORK / "build.txt")
            if i:
                variants[mode]["build"].append(build)
                variants[mode]["edit"].append(rebuild)
            else:
                check(binary, data, edited)
    for mode in modes:
        cmd, env, binary, path, original = jobs[mode]
        path.write_text(original)
        sp.run(cmd, check=True, env=env, stdout=sp.DEVNULL)
        variants[mode]["file_bytes"] = binary.stat().st_size
        for small, answer in edges:
            check(binary, small, answer)
        check(binary, data, expected)
    for i in range(args.runs + 1):
        for mode in rotate(modes, i):
            output = WORK / "stdout.txt"
            row = measure([jobs[mode][2]], ENV, data_path, output)
            if output.read_bytes() != expected:
                raise ValueError((name, mode, i))
            if i:
                variants[mode]["run"].append(row)
    for mode, samples in variants.items():
        print(name, mode, *(round(median(r[0] for r in samples[k]), 3)
                            for k in ("build", "edit", "run")),
              round(median(r[1] for r in samples["run"]) / 2**20, 3), flush=True)
    return dict(bytes=len(data), input_sha256=sha(data), stdout_sha256=sha(expected),
                edit=edit, edit_stdout_sha256=sha(edited), edge_cases=len(edges), modes=variants)


def profile(stages, repeats, expected):
    source = WORK / "logquery.cl"
    answers = {}
    for i in range(repeats + 1):
        for label in rotate(list(stages), i):
            compiler = stages[label]
            env = dict(ENV, CLUST_PURO="optimize", CLUST_COMPILER_TIMINGS="1")
            start = time.perf_counter_ns()
            part = sp.run([compiler, "emit-llvm", source, *FLAGS], env=env,
                          capture_output=True, check=True)
            emit_ms = (time.perf_counter_ns() - start) / 1e6
            ir = part.stdout
            output = WORK / ("profile-" + label)
            output.unlink(missing_ok=True)
            start = time.perf_counter_ns()
            sp.run([*CLANG, "-", "-o", output], input=ir, check=True)
            clang_ms = (time.perf_counter_ns() - start) / 1e6
            if not i:
                check(output, (WORK / "events.tsv").read_bytes(), expected)
                answers[label] = dict(compiler_sha256=digest(compiler), ir_sha256=sha(ir), samples=[])
            else:
                if sha(ir) != answers[label]["ir_sha256"]:
                    raise ValueError("Non-deterministic IR")
                answers[label]["samples"].append(dict(emit_ms=round(emit_ms, 4),
                    clang_ms=round(clang_ms, 4), timers_ms=timings(part.stderr)))
    return answers


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--before", type=Path)
    parser.add_argument("--base", type=Path)
    parser.add_argument("--stages", type=Path)
    parser.add_argument("--builds", type=int, default=10)
    parser.add_argument("--runs", type=int, default=30)
    parser.add_argument("--cases", nargs="+", choices=[*CASES, "logquery"], default=[*CASES, "logquery"])
    args = parser.parse_args()
    WORK.mkdir(exist_ok=True, parents=True)
    compilers = {"off": CLUST}
    if args.base:
        compilers["base"] = args.base.resolve()
    if args.before:
        compilers["before"] = args.before.resolve()
    compilers["puro"] = CLUST
    cpu = platform.machine()
    if sys.platform == "darwin":
        info = sp.run(["sysctl", "-n", "machdep.cpu.brand_string"], capture_output=True, text=True)
        if info.returncode == 0:
            cpu = info.stdout.strip()
    report = dict(cpu=cpu, host=platform.platform(), python=platform.python_version(),
                  git_base=sp.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
                  compiler_sha256={k: digest(v) for k, v in compilers.items()},
                  tools={t: sp.check_output([t, "--version"], text=True).splitlines()[0]
                         for t in ["rustc", "clang"]}, sources_sha256=sources(), cases={})
    output = WORK / "samples.json"
    for name in args.cases:
        report["cases"][name] = suite(name, args, compilers)
        output.write_text(json.dumps(report, indent=2) + "\n")
    if "logquery" in args.cases:
        stages = {}
        if args.stages:
            for label in ("profile-before", "evidence", "dense", "flow", "fixed"):
                stages[label] = args.stages.resolve() / label
        stages["puro"] = CLUST
        report["phases"] = profile(stages, args.builds, reference((WORK / "events.tsv").read_bytes(), False))
        output.write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
