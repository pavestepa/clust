"""Forced native builds, pre-optimization IR checks and paired async samples."""
import json
import os
from pathlib import Path
import platform
import statistics
import subprocess as sp
import sys
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
BUILD = ROOT / "target/puro"
COMPILER = ROOT / "target/release/clust"
ENV = dict(os.environ, CLUST_RUSTC="/missing", CLUST_CARGO="/missing")
ENV.pop("CLUST_PURO_EXPLAIN", None)


def main():
    if not __debug__:
        raise RuntimeError("run with assertions enabled")
    BUILD.mkdir(parents=True, exist_ok=True)
    sp.run(["cargo", "build", "--release", "--locked", "-p", "clust", "-p", "clust-runtime"],
           cwd=ROOT, check=True)
    report = dict(host=platform.platform(), revision=sp.check_output(
        ["git","rev-parse","HEAD"], cwd=ROOT, text=True).strip(), variants={})
    for mode in ("off", "optimize"):
        env = dict(ENV, CLUST_PURO=mode)
        variant = dict(samples=[])
        report["variants"][mode] = variant
        for case in ("child", "fields"):
            source = HERE / (case + ".cl")
            output = BUILD / (case + "-" + mode)
            ir = sp.check_output([COMPILER, "emit-llvm", source, "--release"], env=env, text=True)
            output.with_suffix(".ll").write_text(ir)
            if case == "child":
                variant["child_calloc_sites"] = ir.count("call ptr @calloc(")
                assert variant["child_calloc_sites"] == (mode == "off")
                assert ("%child.slot =" in ir) == (mode == "optimize")
                probe = BUILD / ("probe-" + mode)
                probe_ir = probe.with_suffix(".ll")
                probe_ir.write_text(ir.replace("@calloc(", "@probe_calloc("))
                sp.run(["clang", "-O3", "-Wno-override-module", probe_ir, HERE / "allocation_probe.c",
                        COMPILER.with_name("libclust_runtime.a"), "-lpthread", "-ldl", "-lm",
                        *(["-liconv"] if sys.platform == "darwin" else []), "-o", probe], check=True)
                stats = sp.run([probe], check=True, capture_output=True, timeout=20)
                calls, requested = map(int, stats.stderr.split())
                assert calls == (1000000 if mode == "off" else 0)
                variant.update(child_calloc_calls=calls, child_requested_bytes=requested)
            else:
                variant["field_memcpy_sites"] = ir.count("call void @llvm.memcpy.")
                assert (variant["field_memcpy_sites"] > 0) == (mode == "off")
                assert ("{ i64, i64, i64, i64 }" in ir) == (mode == "off")
                optimized = sp.check_output(["clang", "-O3", "-Wno-override-module", "-S", "-emit-llvm",
                                              output.with_suffix(".ll"), "-o", "-"], text=True)
                variant["optimized_memcpy_sites"] = optimized.count("call void @llvm.memcpy.")
            sp.run([COMPILER, "build", source, "--release", "-o", output], check=True, env=env)
            sp.run([output], check=True, env=env, timeout=20)
    for i in range(20):
        for mode in (["off", "optimize"] if i % 2 else ["optimize", "off"]):
            start = time.perf_counter_ns()
            process = sp.Popen([BUILD / ("child-" + mode)], env=ENV)
            _, status, usage = os.wait4(process.pid, 0)
            elapsed = (time.perf_counter_ns() - start) / 1e6
            process.returncode = os.waitstatus_to_exitcode(status)
            assert process.returncode == 0
            rss = usage.ru_maxrss * (1 if sys.platform == "darwin" else 1024)
            report["variants"][mode]["samples"].append([round(elapsed, 3), rss])
    for name, variant in report["variants"].items():
        print(name, statistics.median(x[0] for x in variant["samples"]), "ms")
    (BUILD / "samples.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
