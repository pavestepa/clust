"""Paired HTTP/1 measurements with one outstanding request and optional PostgreSQL."""
import argparse
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import platform
import statistics
import subprocess as sp
import tempfile
import time
from bench import BUILD, COMPILER, CLANG, ENV, HERE, corpus, run
from latency import measure, split_requests


def pg_path(option):
    return sp.check_output([os.getenv("PG_CONFIG", "pg_config"), option], text=True).strip()


@contextmanager
def database(enabled):
    dsn = os.getenv("TODO_DATABASE_URL")
    if not enabled or dsn:
        yield dsn if enabled else None
        return
    # The socket is accessible only inside the mode-0700 directory. Listen
    # on no TCP interfaces and never reuse an existing cluster.
    with tempfile.TemporaryDirectory(prefix="todo-pg-", dir="/tmp") as work:
        binaries = Path(pg_path("--bindir"))
        cluster = Path(work) / "data"
        run([binaries / "initdb", "-D", cluster, "--no-locale", "-E", "UTF8",
             "--auth-local=trust", "--auth-host=reject", "-U", "todo"])
        ctl = [binaries / "pg_ctl", "-D", cluster, "-w"]
        run([*ctl, "-l", Path(work) / "postgres.log", "-o", f"-h '' -k {work}", "start"])
        try:
            yield f"host={work} port=5432 dbname=postgres user=todo connect_timeout=5"
        finally:
            run([*ctl, "-m", "fast", "stop"])


def build_clust(directory, postgres):
    text = (HERE / "clust/main.cl").read_text()
    objects = [directory / "transport.o"]
    run([*CLANG, "-c", "transport.c", "-o", objects[0]])
    if postgres:
        router = (HERE / "clust/postgres.cl").read_text()
        text = text[:text.index("// A record holds")] + router + "\n" + text[text.index("fn readHeader"):]
        adapter = directory / "postgres.o"
        run([*CLANG, "-I", pg_path("--includedir"), "-c", "postgres.c", "-o", adapter])
        objects += [adapter, "-L", pg_path("--libdir"), "-lpq"]
    source = directory / "service.cl"
    source.write_text(text)
    variants = {}
    for name, mode in [("coli", "off"), ("puro", "optimize")]:
        exe = directory / name
        ir = exe.with_suffix(".ll")
        start = time.perf_counter_ns()
        with ir.open("wb") as out:
            run([COMPILER, "emit-llvm", source, "--release", "--overflow-checks=on"],
                env=dict(ENV, CLUST_PURO=mode), stdout=out)
        run([*CLANG, ir, *objects, "-o", exe])
        variants[name] = (exe, (time.perf_counter_ns() - start) / 1e6)
        assert ("@queryTodo(" in ir.read_text()) == postgres
        assert ("bytes.fast:" in ir.read_text()) == (mode == "optimize")
    return variants


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--postgres", action="store_true")
    parser.add_argument("--clust-only", action="store_true")
    parser.add_argument("--build-only", action="store_true")
    parser.add_argument("--pipes", action="store_true")
    parser.add_argument("--rounds", type=int, default=2048)
    parser.add_argument("--samples", type=int, default=5)
    args = parser.parse_args()
    if not __debug__ or not 32 <= args.rounds <= 4096 or args.rounds % 16 or args.samples < 1:
        parser.error("enable assertions, use 32..4096 rounds in groups of 16 and positive samples")
    directory = BUILD / ("postgres" if args.postgres else "memory")
    directory.mkdir(parents=True, exist_ok=True)
    run(["cargo", "build", "--release", "--locked", "-p", "clust"])
    variants = build_clust(directory, args.postgres)
    if not args.clust_only:
        for name in ["axum", "hyper"]:
            binary = "todo-" + name
            target = directory / name
            start = time.perf_counter_ns()
            run(["cargo", "build", "--release", "--manifest-path", "axum/Cargo.toml",
                 "--bin", binary, "--target-dir", target] + (["--features", "postgres"] if args.postgres else []))
            variants[name] = (target / "release" / binary, (time.perf_counter_ns() - start) / 1e6)
    if args.build_only:
        return
    payload, expected = corpus(args.rounds)
    requests = list(split_requests(payload))
    data = dict(host=platform.platform(), postgres=args.postgres, transport="pipes" if args.pipes else "tcp",
                concurrency=1, warmup=82, sha256=hashlib.sha256(payload).hexdigest(),
                revision=sp.check_output(["git","rev-parse","HEAD"], cwd=HERE, text=True).strip(), variants={})
    for name, (exe, duration) in variants.items():
        data["variants"][name] = dict(build_ms=duration, binary_bytes=exe.stat().st_size,
            binary_sha256=hashlib.sha256(exe.read_bytes()).hexdigest(), samples=[])
    names = list(variants)
    with database(args.postgres) as dsn:
        for i in range(args.samples):
            offset = i % len(names)
            for name in names[offset:] + names[:offset]:
                metrics = {}
                measure(name, requests, expected, not args.pipes, executable=variants[name][0], metrics=metrics, dsn=dsn)
                data["variants"][name]["samples"].append(metrics)
    for name, variant in data["variants"].items():
        variant["median"] = {key: statistics.median(sample[key] for sample in variant["samples"])
                             for key in ("requests_per_second", "p50_us", "p99_us", "peak_rss_bytes")}
        print(name, variant["median"])
    path = directory / (data["transport"] + ("-clust" if args.clust_only else "") + ".json")
    path.write_text(json.dumps(data, indent=2) + "\n")
    print(path)


if __name__ == "__main__":
    main()
