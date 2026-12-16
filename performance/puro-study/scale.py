"""Measure the cost of following a call chain and the cost of finding no opportunity."""
import hashlib
import json
from pathlib import Path
import random
import shutil
import subprocess as sp
from statistics import median
import sys
import tempfile
import time

from study import BASE, ENV, FLAGS, HERE, OUT, ROOT, command, compile_ir, compiler
from study import emit, schedule, sha, toolchains

sys.path.insert(0, str(ROOT / "performance/logquery"))
from phases import timings


def program(n, forward):
    if not forward:
        functions = [f"fn inc{i}(n:i32):i32 {{return n+1;}}" for i in range(n)]
        calls = [f"v=inc{i}(v);" for i in range(n)]
        return "\n".join(functions + ["fn main():i32 { var v=0;"] + calls +
                         ["println(v);return 0;}"]), n
    code = ["""fn sum(v:Array<u64>):u64 {
        var i:usize=0; var n:u64=0;
        while i<v.len() { n+=v.at(i); i+=1; }
        return n;
    }"""]
    previous = "sum"
    for i in range(n):
        code.append(f"fn hop{i}(v:Array<u64>):u64 {{return {previous}(v);}}")
        previous = f"hop{i}"
    code.append("fn main():i32 {var a:Array<u64> = []; var i:u64=0;"
                "while i<1024 {a.push(i);i+=1;} println(" + previous + "(a));return 0;}")
    return "\n".join(code), sum(range(1024))


def limit_probe(d):
    # This is a causal control in the disposable tree only. The published
    # prototype keeps the production limit. Never reuse this compiler for timings.
    path = d / "tree/compiler/core/src/mir/returns/view_inference.rs"
    source = d / "limit.cl"
    code, expected = program(512, True)
    source.write_text(code)
    records = dict(helpers=512, source=sha(source), rejected=[], controls=[])
    for mode in ("off", "stock", "prototype"):
        exe, env = compiler(d, mode)
        p = sp.run([exe, "emit-llvm", source, *FLAGS], capture_output=True, timeout=60, env=env)
        error = "error[E0395]: recursive result provenance exceeds the supported analysis limit"
        assert p.returncode > 0 and error in p.stderr.decode() and not p.stdout, p.stderr
        records["rejected"].append(dict(mode=mode, rounds=512, diagnostic=error))
    body = path.read_text()
    assert body.count("for _ in 0..512 {") == 1
    path.write_text(body.replace("for _ in 0..512 {", "for _ in 0..1024 {"))
    command(["cargo", "build", "--release", "--locked", "-p", "clust"],
            env=dict(ENV, CARGO_TARGET_DIR=str(d / "tree/target")), cwd=d / "tree")
    exe = d / "control"
    shutil.copy2(d / "tree/target/release/clust", exe)
    for mode in ("off", "prototype"):
        _, env = compiler(d, mode)
        result = command([exe, "emit-llvm", source, *FLAGS],
                         env=dict(env, CLUST_PURO_EXPLAIN="1"), text=True)
        fused = "streaming reduction" in result.stderr
        assert fused == (mode == "prototype")
        value = command([compile_ir(d, result.stdout)], env=ENV).stdout.decode()
        assert value == f"{expected}\n"
        records["controls"].append(dict(mode=mode, rounds=1024, streaming=fused,
                                        output=value, ir_bytes=len(result.stdout)))
    return records


def main():
    if not __debug__:
        raise SystemExit("Assertions must be enabled")
    OUT.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        d = Path(tmp)
        toolchains(d)
        report = dict(base=BASE, patch=sha(HERE / "prototype.patch"),
                      compiler=sha(d / "prototype"), cases=[])
        for forward in [False, True]:
            for n in ((16, 128, 256) if forward else (16, 128, 512)):
                source = d / "scale.cl"
                code, expected = program(n, forward)
                source.write_text(code)
                modes = ["stock", "prototype"]
                item = dict(forward=forward, functions=n, source=sha(source), samples={})
                for mode in modes:
                    ir, decisions = emit(d, source, mode)
                    assert any("streaming reduction" in s for s in decisions) == (
                        forward and mode == "prototype")
                    result = command([compile_ir(d, ir)], env=ENV)
                    assert result.stdout == f"{expected}\n".encode()
                    item["samples"][mode] = dict(ir_bytes=len(ir), values=[],
                                                 ir=hashlib.sha256(ir.encode()).hexdigest())
                for i, pos, mode in schedule(modes, 12, random.Random(14791)):
                    exe, env = compiler(d, mode)
                    env["CLUST_COMPILER_TIMINGS"] = "1"
                    start = time.perf_counter_ns()
                    r = command([exe, "emit-llvm", source, *FLAGS], env=env)
                    ms = (time.perf_counter_ns() - start) / 1e6
                    sample = item["samples"][mode]
                    assert hashlib.sha256(r.stdout).hexdigest() == sample["ir"]
                    if i:
                        sample["values"].append([ms, timings(r.stderr)["PURO"], pos])
                if not forward:
                    assert item["samples"]["stock"]["ir"] == item["samples"]["prototype"]["ir"]
                report["cases"].append(item)
                print("chain" if forward else "scalar", n, [
                    [round(median(x[j] for x in s["values"]), 3) for j in (0, 1)]
                    for s in item["samples"].values()], flush=True)
        report["limit"] = limit_probe(d)
        (OUT / "scale.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
