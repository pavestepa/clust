"""Reproducible, sequential Todo HTTP replay. No sockets or database required."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import statistics
import subprocess as sp
import sys
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
BUILD = ROOT / "target/todo"
COMPILER = ROOT / "target/release/clust"
CLANG = ["clang", "-O3", "-Wno-override-module"]
ENV = dict(os.environ, CLUST_RUSTC="/missing", CLUST_CARGO="/missing")
for key in ("TODO_PORT", "TODO_BATCH", "CLUST_PURO_EXPLAIN", "CLUST_COMPILER_TIMINGS"):
    ENV.pop(key, None)


def frame(method, path, body=b""):
    return (f"{method} {path} HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\n"
            f"Content-Length: {len(body)}\r\n\r\n").encode() + body


def corpus(rounds):
    requests, expected = [], []
    def add(method, suffix, status, result, data=None):
        body = b"" if data is None else json.dumps(
            data, ensure_ascii=False, separators=(",", ":")).encode()
        requests.append(frame(method, "/todos" + suffix, body))
        expected.append((status, result))

    for i in range(1, rounds + 1):
        title = ('Task "A" 🌍 ' + str(i) + "x" * (i % 80))
        row = dict(id=i, title=title, done=False)
        path = f"/{i}"
        add("POST", "", 201, row, dict(title=title))
        add("GET", path, 200, row)
        row = dict(row, done=True)
        add("PATCH", path, 200, row, dict(done=True))
        row = dict(row, title="updated")
        add("PATCH", path, 200, row, dict(title="updated"))
        if i % 16 == 0:
            add("GET", "", 200, [dict(row, id=k) for k in range(i - 15, i + 1)])
            for j in range(i - 15, i + 1):
                add("DELETE", f"/{j}", 200, None)
            add("GET", path, 404, {"error": True})
    return b"".join(requests), expected


def validate(data, expected):
    pos = 0
    for i, want in enumerate(expected):
        end = data.index(b"\r\n\r\n", pos)
        lines = data[pos:end].split(b"\r\n")
        headers = dict(line.lower().split(b": ", 1) for line in lines[1:])
        assert headers[b"content-type"].startswith(b"application/json")
        pos = end + 4 + int(headers[b"content-length"])
        got = (int(lines[0].split()[1]), json.loads(data[end + 4:pos]))
        assert got == want, (i, got, want)
    assert pos == len(data), (pos, len(data))


def run(args, **kw):
    return sp.run(args, cwd=HERE, check=True, **kw)


def timed(args, env, src=None, dst=None):
    start = time.perf_counter_ns()
    proc = sp.Popen(args, cwd=HERE, env=env, stdin=src, stdout=dst)
    _, status, usage = os.wait4(proc.pid, 0)
    elapsed = (time.perf_counter_ns() - start) / 1e6
    proc.returncode = os.waitstatus_to_exitcode(status)
    if proc.returncode:
        raise RuntimeError((args, proc.returncode))
    return elapsed, usage.ru_maxrss * (1 if sys.platform == "darwin" else 1024)


def build(mode, edit):
    name = "coli" if mode == "off" else "puro"
    exe = BUILD / name
    ir = exe.with_suffix(".ll")
    src = BUILD / (name + ".cl")
    text = (HERE / "clust/main.cl").read_text()
    if edit:
        text = text.replace("count == 4096", "count == 4095")
    else:
        exe.unlink(missing_ok=True)
        ir.unlink(missing_ok=True)
    src.write_text(text)
    with ir.open("wb") as out:
        front, rss = timed([COMPILER, "emit-llvm", src, "--release", "--overflow-checks=on"],
                           dict(ENV, CLUST_PURO=mode), dst=out)
    backend, clang_rss = timed([*CLANG, ir, BUILD / "transport.o", "-o", exe], ENV)
    return [round(front + backend, 3), max(rss, clang_rss)]


def check_errors(exe):
    error = {"error": True}
    for bad in [b'{}', b'{"title":""}', b'{"title":"\\ud800"}', b'{"title":"\xff"}',
                b'{"title":"x","done":true}', b'{"title":"x"}0', b'{"title":"a\nb"}',
                b'{"title":"' + b'z'*125 + b'"}']:
        response = run([exe], input=frame("POST", "/todos", bad) + frame("GET", "/todos"),
                       capture_output=True, env=ENV)
        validate(response.stdout, [(400, error), (200, [])])
    good = b' { "title" : "\\ud83c\\udf0d" } '
    validate(run([exe], input=frame("POST", "/todos", good), capture_output=True, env=ENV).stdout,
             [(201, dict(id=1, title="🌍", done=False))])
    for extra in [b"Content-Length: 4", b"Transfer-Encoding: chunked", b"Host: second", b"X: one\nY: two"]:
        data = frame("GET", "/todos").replace(b"Host:", extra + b"\r\nHost:")
        response = sp.run([exe], input=data, capture_output=True, env=ENV)
        validate(response.stdout, [(400, error)])


def check_boundaries(exe):
    # Force each possible split of the delimiter across a 16 KiB refill.
    def padded(n):
        base = frame("GET", "/todos")
        assert n >= len(base) + 4
        return base.replace(b"Host:", b"X:" + b"a" * (n - len(base) - 4) + b"\r\nHost:")

    for split in [1, 2, 3]:
        data = padded(8192) + padded(7900) + padded(292 + 4 - split)
        data += frame("GET", "/todos")
        response = run([exe], input=data, capture_output=True, env=ENV)
        validate(response.stdout, [(200, [])] * 4)
    for data in [padded(8193), frame("GET", "/todos")[:-1],
                 frame("POST", "/todos", b'{"title":"short"}')[:-1]]:
        response = sp.run([exe], input=data, capture_output=True, env=ENV, timeout=5)
        validate(response.stdout, [(400, {"error": True})])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--axum", action="store_true")
    parser.add_argument("--rust-replay", action="store_true")
    parser.add_argument("--prebuilt-replay", type=Path)
    parser.add_argument("--samples", type=int, default=9)
    parser.add_argument("--replay-samples", type=int)
    parser.add_argument("--rounds", type=int, default=2048)
    args = parser.parse_args()
    assert 16 <= args.rounds <= 4096 and args.rounds % 16 == 0 and args.samples > 0
    replay_samples = args.replay_samples if args.replay_samples is not None else args.samples
    assert replay_samples > 0
    BUILD.mkdir(parents=True, exist_ok=True)
    run(["cargo", "build", "--release", "--locked", "-p", "clust"])
    run([*CLANG, "-c", "transport.c", "-o", BUILD / "transport.o"])
    payload, expected = corpus(args.rounds)
    source = BUILD / "requests.http"
    source.write_bytes(payload)
    names = ["coli", "puro"]
    if sys.platform == "darwin" and platform.machine() == "arm64":
        run([*CLANG, "direct.s", "-o", BUILD / "direct"])
        names.append("direct")
    if args.rust_replay or args.prebuilt_replay:
        if not args.prebuilt_replay:
            run(["cargo", "build", "--release", "--locked", "--manifest-path", "rust-replay/Cargo.toml",
                 "--target-dir", BUILD / "rust"])
        names.append("rust-replay")
    if args.axum:
        run(["cargo", "build", "--release", "--manifest-path", "axum/Cargo.toml",
             "--target-dir", BUILD / "rust"])
        names.append("axum")
    sources = hashlib.sha256()
    for path in sorted([*HERE.rglob("*.rs"), *HERE.glob("*.c"), HERE / "direct.s", HERE / "bench.py",
                        HERE / "clust/main.cl", *ROOT.glob("stdlib/*.cl"), *ROOT.glob("compiler/**/*.rs"),
                        *ROOT.glob("cli/src/**/*.rs")]):
        if "target" not in path.parts:
            sources.update(path.relative_to(ROOT).as_posix().encode())
            sources.update(path.read_bytes())
    results = dict(output_mode="batched", source_hash=sources.hexdigest(), host=platform.platform(), requests=len(expected), input_bytes=len(payload),
                   sha256=hashlib.sha256(payload).hexdigest(),
                   clang=sp.check_output(["clang", "--version"], text=True).splitlines()[0],
                   revision=sp.check_output(["git", "rev-parse", "HEAD"], cwd=HERE, text=True).strip(),
                   variants={name: dict(replay=[], clean=[], edit=[]) for name in names})
    variants = results["variants"]
    for i in range(args.samples + 1):
        for mode in (["off", "optimize"] if i % 2 else ["optimize", "off"]):
            variant = variants["coli" if mode == "off" else "puro"]
            for edit in (False, True):
                sample = build(mode, edit)
                if i:
                    variant["edit" if edit else "clean"].append(sample)
    for name, mode in [("coli", "off"), ("puro", "optimize")]:
        build(mode, False)
        exe = BUILD / name
        check_errors(exe)
        check_boundaries(exe)
        ir = exe.with_suffix(".ll")
        if mode == "optimize":
            for op in ("bytes.fast:", "@llvm.memmove", "@llvm.memset", "bytes.test:"):
                assert op in ir.read_text(), f"missing byte plan {op}"
        else:
            analysis = run([COMPILER, "emit-llvm", BUILD / "coli.cl", "--release", "--overflow-checks=on"],
                           capture_output=True, env=dict(ENV, CLUST_PURO="analyze"))
            assert analysis.stdout == ir.read_bytes()
        run([*CLANG, "-S", "-emit-llvm", ir, "-o", exe.with_suffix(".opt.ll")])
        probe = BUILD / "probe.ll"
        probe.write_text(ir.read_text().replace("@realloc(", "@probe_alloc(").replace("@free(", "@probe_free("))
        run([*CLANG, probe, BUILD / "transport.o", "allocations.c", "-o", BUILD / "probe"])
        stats = run([BUILD / "probe"], input=payload, capture_output=True, env=ENV)
        validate(stats.stdout, expected)
        variants[name]["vector_allocations"] = list(map(int, stats.stderr.split()))
    reference = None
    for i in range(replay_samples + 1):
        offset = i % len(names)
        for name in names[offset:] + names[:offset]:
            exe = BUILD / ("rust/release/todo-axum" if name == "axum" else name)
            if name == "rust-replay":
                exe = args.prebuilt_replay.resolve() if args.prebuilt_replay else BUILD / "rust/release/rust-replay"
            output = BUILD / f"{name}.http"
            with source.open("rb") as src, output.open("wb") as dst:
                elapsed, rss = timed([exe], dict(ENV, TODO_BATCH="1"), src, dst)
            response = output.read_bytes()
            validate(response, expected)
            if name in ("coli", "puro", "direct"):
                if reference is None:
                    reference = response
                    results["response_sha256"] = hashlib.sha256(response).hexdigest()
                assert response == reference, f"different HTTP bytes from {name}"
            variants[name]["binary_bytes"] = exe.stat().st_size
            if i:
                variants[name]["replay"].append([round(elapsed, 3), rss])
    for name, metrics in variants.items():
        median = statistics.median(x[0] for x in metrics["replay"])
        print(name, median, "ms", round(len(expected)*1000/median), "requests/s")
    (BUILD / "samples.json").write_text(json.dumps(results, indent=2) + "\n")


if __name__ == "__main__":
    main()
