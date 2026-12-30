"""Build and validate the full collection API, then replay identical HTTP streams."""
import hashlib
import os
import json
from pathlib import Path
import platform
import shutil
import subprocess as sp
import sys

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import bench

OUT = bench.ROOT / "target/todo-objects/batch"
ENV = {k: v for k, v in bench.ENV.items() if not k.startswith(("CLUST_", "TODO_"))}
ENV.update(CLUST_PURO="optimize", TODO_BATCH="1")
if "CLUST_PURO_MODELS" in os.environ:
    ENV["CLUST_PURO_MODELS"] = os.environ["CLUST_PURO_MODELS"]
SOURCES = {"flat": HERE.parent / "clust/main.cl", "objects": HERE / "main.cl"}


def digest(data):
    return hashlib.sha256(data).hexdigest()


def build(name):
    exe = OUT / name
    ir = exe.with_suffix(".ll")
    with ir.open("wb") as stream:
        front, rss = bench.timed([bench.COMPILER, "emit-llvm", SOURCES[name], "--release",
                                  "--overflow-checks=on"], ENV, dst=stream)
    back, clang_rss = bench.timed([*bench.CLANG, ir, OUT / "transport.o", "-o", exe], ENV)
    return dict(build_ms=front + back, peak_bytes=max(rss, clang_rss))


def check_routes(exe):
    bench.check_errors(exe)
    bench.check_boundaries(exe)
    error = {"error": True}
    a = dict(id=1, title="first", done=False)
    b = dict(id=2, title="second", done=False)
    # Interleave two IDs and verify rejected patches do not change either.
    tests = [
        ("POST", "", b'{"title":"first"}', 201, a),
        ("POST", "", b'{"title":"second"}', 201, b),
        ("PATCH", "/1", b'{"done":true}', 200, dict(a, done=True)),
        ("PATCH", "/2", b'{"done":null}', 400, error),
        ("PATCH", "/1", b'{"title":""}', 400, error),
        ("GET", "", b"", 200, [dict(a, done=True), b]),
        ("PATCH", "/1", b'{"done":false}', 200, a),
        ("DELETE", "/1", b"", 200, None),
        ("DELETE", "/1", b"", 404, error),
        ("PATCH", "/1", b'{}', 404, error),
        ("GET", "/0", b"", 404, error),
        ("GET", "/4097", b"", 404, error),
        ("GET", "", b"", 200, [b]),
    ]
    data = b"".join(bench.frame(method, "/todos" + path, body)
                    for method, path, body, _, _ in tests)
    bench.validate(sp.check_output([exe], input=data, env=ENV), [(s, r) for *_, s, r in tests])


def allocations(name, payload, expected):
    # Count vector reallocations in a separate executable, outside timed rounds.
    ir = (OUT / (name + ".ll")).read_text()
    probe = OUT / "probe.ll"
    probe.write_text(ir.replace("@realloc(", "@probe_alloc(").replace("@free(", "@probe_free("))
    exe = OUT / "probe"
    bench.run([*bench.CLANG, probe, OUT / "transport.o", "allocations.c", "-o", exe])
    result = bench.run([exe], input=payload, capture_output=True, env=ENV)
    bench.validate(result.stdout, expected)
    calls, requested, peak, live = map(int, result.stderr.split())
    assert calls and live == 0
    return dict(calls=calls, requested_bytes=requested, peak_bytes=peak, live_bytes=live)


def main():
    if not __debug__:
        raise SystemExit("Enable assertions")
    OUT.mkdir(parents=True, exist_ok=True)
    bench.run([*bench.CLANG, "-c", "transport.c", "-o", OUT / "transport.o"])
    payload, expected = bench.corpus(4096)
    src = OUT / "input.http"
    src.write_bytes(payload)
    report = dict(host=platform.platform(), requests=len(expected), input_sha256=digest(payload),
                  compiler=digest(bench.COMPILER.read_bytes()), samples=[], build=[], allocations={},
                  sources={str(p.relative_to(bench.HERE)): digest(p.read_bytes()) for p in
                           [*SOURCES.values(), HERE / "domain.cl", HERE / "repository.cl",
                            bench.HERE / "transport.c"]})
    for i in range(9):
        for name in list(SOURCES)[::1 if i % 2 else -1]:
            row = build(name)
            if i:
                report["build"].append(dict(round=i, mode=name, **row))
    for name in SOURCES:
        check_routes(OUT / name)
        report["allocations"][name] = allocations(name, payload, expected)
        full = payload + bench.frame("POST", "/todos", b'{"title":"full"}')
        bench.validate(sp.check_output([OUT / name], input=full, env=ENV),
                       expected + [(409, {"error": True})])
    names = list(SOURCES)
    if (sys.platform, platform.machine()) == ("darwin", "arm64"):
        bench.run([*bench.CLANG, "direct.s", "-o", OUT / "direct"])
        names.append("direct")
    rust = bench.BUILD / "rust"
    bench.run(["cargo", "build", "--release", "--offline", "--locked", "--bin", "todo-hyper",
               "--manifest-path", "axum/Cargo.toml", "--target-dir", rust], env=ENV)
    shutil.copy2(rust / "release/todo-hyper", OUT / "hyper")
    names.append("hyper")
    report["binaries"] = {name: digest((OUT / name).read_bytes()) for name in names}
    rounds = 8 * len(names)
    for i in range(rounds + 1):
        offset = i % len(names)
        for name in names[offset:] + names[:offset]:
            out = OUT / "reply.http"
            with src.open("rb") as f, out.open("wb") as g:
                ms, rss = bench.timed([OUT / name], ENV, f, g)
            response = out.read_bytes()
            if i == 0 or name == "hyper":
                bench.validate(response, expected)
            # Hyper emits a time-dependent Date header. Compare every parsed
            # response with the oracle. Other engines also match byte for byte.
            if name != "hyper":
                key = digest(response)
                assert report.setdefault("response_sha256", key) == key
            if i:
                report["samples"].append(dict(round=i, mode=name, elapsed_ms=ms,
                                              peak_rss_bytes=rss, rps=round(len(expected)*1000/ms)))
    (OUT / "batch.json").write_text(json.dumps(report, indent=2) + "\n")
    print("Validated collection API, boundaries, allocation probes and all replay rounds.")


if __name__ == "__main__":
    main()
