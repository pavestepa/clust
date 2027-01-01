"""Paired HTTP/1 measurements with one outstanding request and optional PostgreSQL."""
import argparse
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import platform
import subprocess as sp
import tempfile
import time
from bench import BUILD, COMPILER, CLANG, ENV, HERE, corpus, run
from latency import measure, split_requests, WARMUP
import reports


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
        text = text[:text.index("// A record holds")] + router + "\n" + text[text.index("fn read_header"):]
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
        assert ("@query_todo(" in ir.read_text()) == postgres
        assert ("bytes.fast:" in ir.read_text()) == (mode == "optimize")
    return variants


def build_arm64(directory):
    exe = directory / "arm64"
    start = time.perf_counter_ns()
    run([*CLANG, "postgres_arm64.s", directory / "transport.o", directory / "postgres.o",
         "-L", pg_path("--libdir"), "-lpq", "-o", exe])
    return exe, (time.perf_counter_ns() - start) / 1e6


def benchmark(directory, variants, args):
    payload, expected = corpus(args.rounds)
    requests = list(split_requests(payload))
    data = dict(host=platform.platform(), postgres=args.postgres,
                transport="pipes" if args.pipes else "tcp", concurrency=1,
                warmup=WARMUP, requests=len(requests) - WARMUP, rounds=args.samples,
                sha256=hashlib.sha256(payload).hexdigest(),
                revision=sp.check_output(["git", "rev-parse", "HEAD"], cwd=HERE, text=True).strip(),
                status="running", variants={})
    if args.postgres:
        data.update(libpq=pg_path("--version"), sql_sha256=hashlib.sha256(
            (HERE / "postgres.c").read_bytes()).hexdigest(),
            database="external" if os.getenv("TODO_DATABASE_URL") else "private")
    for name, (exe, duration) in variants.items():
        data["variants"][name] = dict(build_ms=round(duration, 3), binary_bytes=exe.stat().st_size,
            binary_sha256=hashlib.sha256(exe.read_bytes()).hexdigest(), samples=[])
    output = reports.create_directory(args.results or directory / "runs")
    reports.save(output, data)
    names = list(variants)
    try:
        with database(args.postgres) as dsn:
            for i in range(args.samples):
                offset = i % len(names)
                print(f"Round {i + 1}/{args.samples}", flush=True)
                for pos, name in enumerate(names[offset:] + names[:offset], start=1):
                    metrics = {"round": i + 1, "position": pos}
                    latencies = measure(name, requests, expected, not args.pipes, executable=variants[name][0],
                                        metrics=metrics, dsn=dsn)
                    trace = f"{name}-{i+1:02d}-ns.json"
                    reports.atomic(output / trace, json.dumps(latencies) + "\n")
                    metrics["latencies_ns"] = trace
                    data["variants"][name]["samples"].append(metrics)
                    reports.save(output, data)
    except BaseException as error:
        data["status"] = "incomplete"
        data["error_type"] = type(error).__name__
        reports.save(output, data)
        raise
    data["status"] = "complete"
    reports.save(output, data)
    if not args.arm64:
        # Keep the original latest-result path for existing analysis scripts.
        suffix = "-clust" if args.clust_only else ""
        reports.atomic(directory / (data["transport"] + suffix + ".json"),
                       (output / "results.json").read_text())
    print((output / "summary.md").read_text())
    print("Saved results:", output)
    return data


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--postgres", action="store_true")
    parser.add_argument("--clust-only", action="store_true")
    parser.add_argument("--arm64", action="store_true", help="include the Darwin ARM64 PostgreSQL control")
    parser.add_argument("--results", type=Path, help="parent directory for timestamped results")
    parser.add_argument("--build-only", action="store_true")
    parser.add_argument("--pipes", action="store_true")
    parser.add_argument("--rounds", type=int, default=2048)
    parser.add_argument("--samples", type=int, default=5)
    args = parser.parse_args()
    if not __debug__ or not 32 <= args.rounds <= 4096 or args.rounds % 16 or args.samples < 1:
        parser.error("enable assertions, use 32..4096 rounds in groups of 16 and positive samples")
    if args.arm64 and (not args.postgres or args.clust_only):
        parser.error("--arm64 requires --postgres and all Rust controls")
    if args.arm64 and (platform.system(), platform.machine()) != ("Darwin", "arm64"):
        parser.error("--arm64 requires native arm64 Python and Clang on macOS")
    directory = BUILD / ("postgres" if args.postgres else "memory")
    directory.mkdir(parents=True, exist_ok=True)
    run(["cargo", "build", "--release", "--locked", "-p", "clust", "--target-dir", COMPILER.parents[1]])
    variants = build_clust(directory, args.postgres)
    if args.arm64:
        variants["arm64"] = build_arm64(directory)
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
    benchmark(directory, variants, args)


if __name__ == "__main__":
    main()
