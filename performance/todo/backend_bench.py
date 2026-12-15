"""Checked builds, allocation probes and sequential HTTP for the Todo service."""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import re
import statistics
import subprocess as sp
import sys

import bench
from bench import CLANG, COMPILER, HERE, check_boundaries, check_errors, corpus, frame, run, timed, validate
from socket_bench import ENV, OUT, digest, metadata
from sustained import steady

CLUST_ENV = dict(ENV, CLUST_RUSTC="/missing", CLUST_CARGO="/missing")
BATCH = dict(ENV, TODO_BATCH="1")
TRANSPORT = OUT / "transport.o"
SOURCE = OUT / "service.cl"


def dependencies():
    # Keep rustc's dependency artifacts and Clust's C transport outside build timings.
    artifacts = run(["cargo", "build", "--release", "--locked", "--message-format=json",
                     "--manifest-path", "axum/Cargo.toml", "--target-dir", OUT / "rust"],
                    env=ENV, stdout=sp.PIPE)
    paths, libraries = set(), {}
    for item in map(json.loads, artifacts.stdout.splitlines()):
        if item["reason"] != "compiler-artifact":
            continue
        for path in map(Path, item["filenames"]):
            if path.suffix in (".rlib", ".dylib", ".so"):
                paths.add(path.parent)
                if item["target"]["name"] in ("httparse", "serde", "serde_json", "memchr"):
                    libraries[item["target"]["name"]] = path
    assert len(libraries) == 4
    flags = ["rustc", "--edition=2021", "-Copt-level=3", "-Coverflow-checks=on",
             f"-Clink-arg={TRANSPORT}"]
    for path in sorted(paths):
        flags.extend(["-L", f"dependency={path}"])
    for name, path in sorted(libraries.items()):
        flags.extend(["--extern", f"{name}={path}"])
    (OUT / "sync.rs").write_bytes((HERE / "sync.rs").read_bytes())
    return flags


def clust_cmd(compiler):
    return [compiler, "emit-llvm", SOURCE, "--release", "--overflow-checks=on"]


def build(name, compiler, flags, edit):
    exe = OUT / name
    ir = exe.with_suffix(".ll")
    if not edit:
        exe.unlink(missing_ok=True)
        ir.unlink(missing_ok=True)
    rust = name == "sync"
    source = (HERE / ("domain.rs" if rust else "clust/main.cl")).read_text()
    assert source.count("== 4096") == 1
    if edit:
        source = source.replace("== 4096", "== 4095")
    if rust:
        (OUT / "domain.rs").write_text(source)
        elapsed, rss = timed([*flags, OUT / "sync.rs", "-o", exe], ENV)
        return dict(ms=round(elapsed, 3), peak_rss_bytes=rss)
    SOURCE.write_text(source)
    mode = "off" if name == "coli" else "optimize"
    with ir.open("wb") as stream:
        front, rss = timed(clust_cmd(compiler), dict(CLUST_ENV, CLUST_PURO=mode), dst=stream)
    backend, clang_rss = timed([*CLANG, ir, TRANSPORT, "-o", exe], ENV)
    return dict(ms=round(front+backend, 3), peak_rss_bytes=max(rss, clang_rss),
                emit_ms=round(front, 3), clang_ms=round(backend, 3))


def verify_limit(exe, limit):
    body = b'{"title":"x"}'
    requests = frame("POST", "/todos", body) * 4097
    expected = [(201, dict(id=i+1, title="x", done=False)) for i in range(limit)]
    expected.extend([(409, {"error": True})] * (4097-limit))
    validate(run([exe], env=BATCH, input=requests, capture_output=True).stdout, expected)


def inspect_ir(name, compiler, payload, expected):
    mode = "off" if name == "coli" else "optimize"
    ir = OUT / (name + ".ll")
    result = run(clust_cmd(compiler), env=dict(CLUST_ENV, CLUST_PURO=mode,
                 CLUST_PURO_EXPLAIN="1"), capture_output=True)
    assert result.stdout == ir.read_bytes()
    log = result.stderr.decode()
    assert "PURO emission fallback" not in log and "PURO rejected physical" not in log
    if mode == "off":
        analysis = run(clust_cmd(compiler), env=dict(CLUST_ENV, CLUST_PURO="analyze"),
                       capture_output=True)
        assert analysis.stdout == result.stdout
    else:
        for op in (b"bytes.fast:", b"@llvm.memmove", b"@llvm.memset", b"bytes.test:"):
            assert op in result.stdout, (name, op)
    optimized = OUT / (name + ".opt.ll")
    run([*CLANG, "-S", "-emit-llvm", ir, "-o", optimized])
    probe = OUT / "probe.ll"
    probe.write_bytes(result.stdout.replace(b"@realloc(", b"@probe_alloc(").replace(
        b"@free(", b"@probe_free("))
    run([*CLANG, probe, TRANSPORT, "allocations.c", "-o", OUT / "probe"])
    stats = run([OUT / "probe"], input=payload, capture_output=True, env=BATCH)
    validate(stats.stdout, expected)
    calls, requested, peak, live = map(int, stats.stderr.split())
    assert live == 0
    return dict(ir_sha256=digest(ir), ir_bytes=ir.stat().st_size,
                byte_plans=log.count("decision: bounded byte operation"),
                inline=[line for line in log.splitlines() if "inline=true" in line],
                optimized_ir_bytes=optimized.stat().st_size,
                memchr_calls=optimized.read_text().count("call ptr @memchr("),
                vector_calls=calls, requested_bytes=requested, peak_bytes=peak, live_bytes=live)


def replay(exes, data, expected, samples):
    source, output = OUT / "requests.http", OUT / "responses.http"
    source.write_bytes(data)
    names = list(exes)
    rows = {name: [] for name in names}
    hashes = {}
    for i in range(samples+1):
        offset = i % len(names)
        for name in names[offset:] + names[:offset]:
            with source.open("rb") as src, output.open("wb") as dst:
                ms, rss = timed([exes[name]], BATCH, src, dst)
            wire = output.read_bytes()
            # Date is set by Hyper for each reply. Only remove that header.
            if name in ("axum", "hyper"):
                wire = re.sub(rb"(?im)^date: [^\r\n]*\r\n", b"", wire)
            checksum = hashlib.sha256(wire).hexdigest()
            if i == 0:
                validate(wire, expected)
                hashes[name] = checksum
            assert hashes[name] == checksum, name
            if i:
                rows[name].append(dict(ms=round(ms, 4), peak_rss_bytes=rss))
    assert len({value for k, value in hashes.items() if k not in ("axum", "hyper")}) == 1
    print(len(expected), {n: round(1000*len(expected)/statistics.median(v["ms"] for v in group))
                          for n, group in rows.items()}, flush=True)
    return dict(requests=len(expected), input_bytes=len(data), input_sha256=digest(source),
                output_sha256=hashes, samples=rows)


def timers(compilers, repeats):
    # Collect diagnostics separately to avoid charging logging to wall samples.
    units = {"s": 1000, "ms": 1, "µs": 0.001, "ns": 0.000001}
    series = {name: [] for name, compiler in compilers.items() if compiler}
    for _ in range(repeats):
        for name, rows in series.items():
            mode = "off" if name == "coli" else "optimize"
            result = run(clust_cmd(compilers[name]), capture_output=True,
                         env=dict(CLUST_ENV, CLUST_PURO=mode, CLUST_COMPILER_TIMINGS="1"))
            assert result.stdout == (OUT / (name + ".ll")).read_bytes()
            row = {}
            for line in result.stderr.decode().splitlines():
                match = re.fullmatch(r"Clust compiler: +(.+?) ([0-9.]+)(s|ms|µs|ns)", line)
                if match:
                    key, n, unit = match.groups()
                    row[key] = round(row.get(key, 0) + float(n) * units[unit], 6)
            rows.append(row)
    return series


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--previous", type=Path)
    parser.add_argument("--builds", type=int, default=12)
    parser.add_argument("--samples", type=int, default=24)
    args = parser.parse_args()
    if not __debug__ or min(args.samples, args.builds) < 1:
        parser.error("Use positive sample counts and Python assertions")
    OUT.mkdir(exist_ok=True, parents=True)
    run(["cargo", "build", "--release", "--locked", "-p", "clust", "--bin", "clust"])
    run([*CLANG, "-c", "transport.c", "-o", TRANSPORT])
    bench.ENV = CLUST_ENV
    flags = dependencies()
    compilers = dict(coli=COMPILER, puro=COMPILER, sync=None)
    if args.previous:
        compilers["before"] = args.previous.resolve()
    names = list(compilers)
    report = dict(metadata(args.previous), builds={n: dict(clean=[], edit=[]) for n in names})
    for i in range(args.builds+1):
        offset = i % len(names)
        for name in names[offset:] + names[:offset]:
            for edit in (False, True):
                metrics = build(name, compilers[name], flags, edit)
                if i == 0:
                    verify_limit(OUT / name, 4095 if edit else 4096)
                else:
                    report["builds"][name]["edit" if edit else "clean"].append(metrics)
    print("Clean ms", {n: statistics.median(r["ms"] for r in v["clean"])
                       for n, v in report["builds"].items()}, flush=True)
    payload, expected = corpus(2048)
    report["probes"] = {}
    for name, compiler in compilers.items():
        build(name, compiler, flags, False)
        check_errors(OUT / name)
        check_boundaries(OUT / name)
        if compiler:
            report["probes"][name] = inspect_ir(name, compiler, payload, expected)
    exes = {name: OUT / name for name in names}
    if sys.platform == "darwin" and platform.machine() == "arm64":
        run([*CLANG, "direct.s", "-o", OUT / "direct"])
        exes["direct"] = OUT / "direct"
    exes.update(axum=OUT / "rust/release/todo-axum", hyper=OUT / "rust/release/todo-hyper")
    run(["cargo", "build", "--release", "--locked", "--manifest-path",
         "rust-replay/Cargo.toml", "--target-dir", OUT / "rust"], env=ENV)
    exes["rust-replay"] = OUT / "rust/release/rust-replay"
    report["binaries"] = {name: dict(bytes=path.stat().st_size, sha256=digest(path))
                          for name, path in exes.items()}
    report["crud"] = replay(exes, payload, expected, args.samples)
    sustained = {n: p for n, p in exes.items() if n not in ("axum", "hyper")}
    report["steady"] = replay(sustained, *steady(), args.samples)
    report["timers_ms"] = timers(compilers, args.builds)
    (OUT / "backend.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
