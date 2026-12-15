"""Five-way concurrent HTTP/1 + PostgreSQL benchmark on Apple Silicon."""
import argparse
import csv
import hashlib
import io
import json
import math
import os
from pathlib import Path
import platform
import resource
import selectors
import signal
import statistics
import subprocess as sp
import sys
import tempfile
import time

import native_profile
from bench import COMPILER, HERE, ROOT, run
from compare import database, pg_path
from reports import LABELS, atomic, create_directory

CRATE = HERE / "async_pg"
EXE = CRATE / "target/release/todo-async"
NATIVE_EXE = CRATE / "target/release/todo-native"
PROFILE_EXE = CRATE / "target/profile/release/todo-native"
NATIVE = ("native-coli", "native-puro")
BASELINE = {"before-coli": "native-coli", "before-puro": "native-puro"}
LABELS = {**LABELS, "before-coli": "Baseline COLI", "before-puro": "Baseline PURO",
          "native-coli": "Native Clust COLI", "native-puro": "Native Clust PURO",
          "native-scratch": "PURO with test buffers"}
LEVELS = (1, 16, 64, 256, 1024)
VARIANTS = ("axum", "hyper", "coli", "puro", "arm64")
STEPS = ("insert", "read", "update_done", "update_title", "read", "delete", "read_missing")
FIELDS = ("connections", "variant", "round", "position", "pool", "requests", "elapsed_ms",
          "requests_per_second", "p50_us", "p95_us", "p99_us", "peak_rss_bytes",
          "server_cpu_ms", "raw")


def build(native=False, profile=False, *, server_env=None):
    run(["cargo", "build", "--release", "--locked", "-p", "clust",
         "--target-dir", COMPILER.parents[1]])
    common = ["--release", "--locked", "--manifest-path", CRATE / "Cargo.toml"]
    args = [*common, "--target-dir", CRATE / "target"]
    run(["cargo", "test", *args], env=server_env)
    run(["cargo", "build", *args], env=server_env)
    if native:
        target = (PROFILE_EXE if profile else NATIVE_EXE).parents[1]
        args = [*common, "--target-dir", target, "--no-default-features",
                "--features", "profile" if profile else "native"]
        run(["cargo", "test", *args], env=server_env)
        run(["cargo", "build", *args], env=server_env)


def ensure_descriptors(connections, pool):
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    needed = connections + pool * 2 + 128
    if soft != resource.RLIM_INFINITY and soft < needed:
        if hard != resource.RLIM_INFINITY and hard < needed:
            raise RuntimeError(f"Need at least {needed} file descriptors. Hard limit is {hard}")
        resource.setrlimit(resource.RLIMIT_NOFILE, (needed, hard))


def sql(dsn, statement):
    psql = Path(pg_path("--bindir")) / "psql"
    return sp.check_output([psql, "-XqAt", "-v", "ON_ERROR_STOP=1", "-d", dsn,
                            "-c", statement], text=True, timeout=30).strip()


class LocalAddressUnavailable(RuntimeError):
    """The Rust process could not acquire a loopback address."""


def measure(dsn, name, connections, args):
    # Always restart the whole sample. A failed ramp may have partially
    # warmed the database or left clients in the middle of a CRUD cycle.
    for delay in (5, 15, 30, 60, None):
        with tempfile.TemporaryFile() as log:
            try:
                return attempt(dsn, name, connections, args, log)
            except LocalAddressUnavailable as exc:
                if delay is None:
                    raise
                print(f"{exc}. Retrying the same sample in {delay}s.", flush=True)
            finally:
                log.seek(0)
                lines = log.read().decode(errors="replace").splitlines()
                # Cancelling the ramp closes many partially written requests.
                for line in dict.fromkeys(lines):
                    print(line, file=sys.stderr)
        time.sleep(delay)


def check_address_error(stderr, role):
    # Rust prints the io::ErrorKind even on hosts with localized OS messages.
    if b"kind: AddrNotAvailable" in stderr:
        raise LocalAddressUnavailable(f"{role} could not allocate a local TCP address")


def server_command(name, args, connections=None):
    if name in getattr(args, "live_controls", {}):
        return [args.live_controls[name], "serve", str(args.pool), "native-puro"]
    if args.profile_native:
        requests = (args.cycles + connections * args.warmup) * len(STEPS)
        return [PROFILE_EXE, "serve", str(args.pool), name, str(connections), str(requests)]
    if name in BASELINE:
        return [args.native_baseline, "serve", str(args.pool), BASELINE[name]]
    return [NATIVE_EXE if name in NATIVE else EXE, "serve", str(args.pool), name]


def read_profile(stream, timeout):
    # The finite profile server writes its buffered records only after all clients disconnect.
    deadline = time.monotonic() + timeout
    payload = bytearray()
    with selectors.DefaultSelector() as selector:
        selector.register(stream, selectors.EVENT_READ)
        while True:
            left = deadline - time.monotonic()
            if left <= 0 or not selector.select(timeout=left):
                raise TimeoutError("Native profile drain timed out")
            chunk = os.read(stream.fileno(), 65536)
            if not chunk:
                return json.loads(payload)
            payload.extend(chunk)


def attempt(dsn, name, connections, args, log):
    sql(dsn, "TRUNCATE todo")
    env = dict(os.environ, TODO_DATABASE_URL=dsn)
    if name in NATIVE or name in BASELINE or name in getattr(args, "live_controls", {}):
        env["CLUST_IO_BACKEND"] = "kqueue"
    profile = None
    server = sp.Popen(server_command(name, args, connections),
                      stdout=sp.PIPE, stderr=log, env=env, bufsize=0)
    try:
        with selectors.DefaultSelector() as selector:
            selector.register(server.stdout, selectors.EVENT_READ)
            if not selector.select(timeout=60):
                raise TimeoutError("Server startup timed out")
            line = server.stdout.readline().strip()
            if not line.isdigit():
                log.seek(0)
                check_address_error(log.read(), "Server")
                raise RuntimeError(f"{name} exited before accepting requests")
        client = sp.run([EXE, "load", line.decode(), str(connections), str(args.cycles),
                         str(args.warmup)], capture_output=True, timeout=args.timeout)
        if client.returncode:
            check_address_error(client.stderr, "Load generator")
            print(client.stderr.decode(errors="replace"), file=sys.stderr)
            client.check_returncode()
        payload = client.stdout
        if args.profile_native:
            profile = read_profile(server.stdout, args.timeout)
    finally:
        server.stdout.close()
        if profile is None:
            try:
                os.kill(server.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
        _, status, usage = os.wait4(server.pid, 0)
        server.returncode = os.waitstatus_to_exitcode(status)
    if server.returncode != (0 if args.profile_native else -signal.SIGTERM):
        raise RuntimeError(f"Unexpected {name} server exit {server.returncode}")
    if sql(dsn, "SELECT count(*) FROM todo") != "0":
        raise RuntimeError("The CRUD workload left rows in PostgreSQL")
    result = json.loads(payload)
    if args.profile_native:
        native_profile.attach(result, profile, args.warmup * len(STEPS))
    result["peak_rss_bytes"] = usage.ru_maxrss  # Darwin reports bytes.
    result["server_cpu_ms"] = round((usage.ru_utime + usage.ru_stime) * 1000, 3)
    return result


def summarize(result, connections, cycles, profile=False):
    groups = result["ns_by_connection"]
    expected = cycles // connections * len(STEPS)
    if len(groups) != connections or any(len(group) != expected for group in groups):
        raise ValueError("Incomplete per-connection measurements")
    ordered = sorted(ns for group in groups for ns in group)
    elapsed = result["elapsed_ns"]
    if elapsed <= 0 or ordered[0] <= 0 or ordered[-1] > elapsed:
        raise ValueError("Invalid elapsed time or latency")
    metrics = {f"p{p}_us": ordered[math.ceil(p * len(ordered) / 100) - 1] / 1000
               for p in (50, 95, 99)}
    if profile:
        metrics.update(native_profile.summarize(result))
    return dict(requests=len(ordered), elapsed_ms=elapsed / 1e6,
                requests_per_second=round(len(ordered) * 1e9 / elapsed, 2),
                peak_rss_bytes=result["peak_rss_bytes"], server_cpu_ms=result["server_cpu_ms"],
                **metrics)


def save(output, data):
    csv_file = io.StringIO()
    profile = data.get("profile_native", False)
    fields = FIELDS + (native_profile.FIELDS if profile else ())
    writer = csv.DictWriter(csv_file, fieldnames=fields, lineterminator="\n")
    writer.writeheader()
    writer.writerows(data["samples"])
    lines = [
        "# Async Todo with PostgreSQL", "",
        f'Status **{data["status"]}**. Each server uses {data["pool"]} PostgreSQL sessions. '
        f'{data["cycles"]} measured CRUD cycles per sample. Medians across verified samples.',
        "", "One Tokio thread per process. Axum uses its router on Hyper. Hyper, Clust and "
        "ARM64 use the same Hyper transport. JSON codecs run in each target language. "
        "RSS includes the whole server process. The client and PostgreSQL are separate.",
        "",
    ]
    if "native_sha256" in data:
        lines[4] = ("Native Clust uses its continuation scheduler, kqueue and Clust HTTP handlers. "
                    "The other variants use Tokio and Hyper. Each server runs one owner thread "
                    "and uses the same SQL, pool size and load generator. RSS excludes client and database.")
    if "live_controls" in data:
        lines[4] = ("HTTP/1.1 over loopback TCP with a private PostgreSQL cluster. "
                    "Native Clust uses kqueue. Hyper and Axum use Tokio. "
                    "The buffer control uses four fixed test slots on one thread. "
                    "Server RSS excludes the client and database.")
    if "baseline_sha256" in data:
        lines[4] = ("Paired native comparison on kqueue. Baseline uses the supplied executable. "
                    "Native Clust uses the current build. Both use the same generator and database. "
                    "RSS covers only the server process.")
    if profile:
        lines[4] = ("Instrumented native kqueue builds only. Server RSS includes trace buffers. "
                    "Server CPU includes report serialization after clients disconnect. "
                    "Use uninstrumented builds for performance rankings.")
    if data.get("resumed_after_samples"):
        boundaries = ", ".join(map(str, data["resumed_after_samples"]))
        lines.extend([f"Resumed with a fresh PostgreSQL cluster after sample(s) {boundaries}.", ""])
    lines.extend([
        "| Connections | Variant | Samples | Req/s | p50 µs | p95 µs | p99 µs | Peak RSS MiB |",
        "| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |",
    ])
    for count in data["connections"]:
        for name in data.get("variants", VARIANTS):
            rows = [r for r in data["samples"] if r["connections"] == count and r["variant"] == name]
            if data["status"] == "complete" and len(rows) != data["rounds"]:
                raise ValueError("Missing samples")
            if rows:
                def median(key):
                    return statistics.median(row[key] for row in rows)
                lines.append(f"| {count} | {LABELS[name]} | {len(rows)} | "
                             f"{median('requests_per_second'):.1f} | {median('p50_us'):.1f} | "
                             f"{median('p95_us'):.1f} | {median('p99_us'):.1f} | "
                             f"{median('peak_rss_bytes') / 2**20:.2f} |")
    if profile:
        lines.extend(native_profile.tables(data, LABELS))
    atomic(output / "samples.csv", csv_file.getvalue())
    atomic(output / "summary.md", "\n".join(lines) + "\n")
    atomic(output / "results.json", json.dumps(data, indent=2) + "\n")


def variants_for(args):
    if getattr(args, "live_controls", None):
        return ("hyper", "axum", *NATIVE, *args.live_controls)
    if args.profile_native:
        return NATIVE
    if args.native_baseline:
        return tuple(BASELINE) + NATIVE
    return VARIANTS + NATIVE if args.native else VARIANTS


def schedule(args):
    variants = variants_for(args)
    for i in range(args.samples):
        for index, count in enumerate(args.connections):
            offset = (index + i) % len(variants)
            order = variants[offset:] + variants[:offset]
            for position, name in enumerate(order, 1):
                yield dict(connections=count, variant=name, round=i + 1, position=position,
                           pool=args.pool, raw=f"{count}-{name}-{i + 1}-ns.json")


def validate_resume(output, data, config, plan):
    if data["status"] not in ("running", "incomplete"):
        raise ValueError("Only interrupted runs can be resumed")
    for key, value in config.items():
        if data.get(key) != value:
            raise ValueError(f"Cannot resume with different {key}")
    if len(data["samples"]) > len(plan):
        raise ValueError("Too many samples in checkpoint")
    for row, expected in zip(data["samples"], plan):
        raw = output / expected["raw"]
        metrics = summarize(json.loads(raw.read_text()), expected["connections"], config["cycles"],
                            config.get("profile_native", False))
        if row != {**expected, **metrics}:
            raise ValueError(f"Checkpoint does not match {raw.name}")


def benchmark(args):
    if os.getenv("TODO_DATABASE_URL"):
        raise ValueError("This benchmark requires a private cluster")
    config = dict(host=platform.platform(), postgres=pg_path("--version"),
                  binary_sha256=hashlib.sha256(EXE.read_bytes()).hexdigest(),
                  binary_bytes=EXE.stat().st_size, database="private", pool=args.pool,
                  connections=list(args.connections), rounds=args.samples, cycles=args.cycles,
                  warmup_cycles_per_connection=args.warmup, operations=list(STEPS))
    if args.profile_native:
        config["profile_native"] = True
    if args.native:
        native_exe = PROFILE_EXE if args.profile_native else NATIVE_EXE
        config.update(variants=list(variants_for(args)), native_backend="kqueue",
                      native_sha256=hashlib.sha256(native_exe.read_bytes()).hexdigest(),
                      native_bytes=native_exe.stat().st_size)
    if getattr(args, "live_controls", None):
        config["live_controls"] = {
            name: hashlib.sha256(path.read_bytes()).hexdigest()
            for name, path in args.live_controls.items()
        }
        config["compiler_sha256"] = hashlib.sha256(COMPILER.read_bytes()).hexdigest()
        hashes = [config["native_sha256"], *config["live_controls"].values()]
        if len(set(hashes)) != len(hashes):
            raise ValueError("Expected distinct native control executables")
    if args.native_baseline:
        config["baseline_sha256"] = hashlib.sha256(args.native_baseline.read_bytes()).hexdigest()
        if config["baseline_sha256"] == config["native_sha256"]:
            raise ValueError("Both native executables are identical")
    plan = list(schedule(args))
    if args.resume:
        output = args.resume.resolve()
        data = json.loads((output / "results.json").read_text())
        validate_resume(output, data, config, plan)
        print(f"Verified {len(data['samples'])}/{len(plan)} saved samples in {output}", flush=True)
        data["status"] = "running"
    else:
        output = create_directory(args.results)
        revision = sp.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
        data = dict(status="running", revision=revision, samples=[], **config)
    save(output, data)
    try:
        with database(True) as dsn:
            sql(dsn, "CREATE TABLE todo (id integer PRIMARY KEY, title text NOT NULL, done boolean NOT NULL)")
            if args.resume:
                data.setdefault("resumed_after_samples", []).append(len(data["samples"]))
            for sample in plan[len(data["samples"]):]:
                count, name = sample["connections"], sample["variant"]
                print(f"Round {sample['round']}/{args.samples} | {count} connections | {name}", flush=True)
                result = measure(dsn, name, count, args)
                metrics = summarize(result, count, args.cycles, args.profile_native)
                atomic(output / sample["raw"], json.dumps(result, separators=(",", ":")) + "\n")
                data["samples"].append({**sample, **metrics})
                save(output, data)
                print(f"  {metrics['requests_per_second']:.1f} req/s, p99 {metrics['p99_us']:.1f} us",
                      flush=True)
        data["status"] = "complete"
    except BaseException:
        data["status"] = "incomplete"
        raise
    finally:
        save(output, data)
    print("Summary:", output / "summary.md")
    return output


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--native", action="store_true", help="include native Clust on kqueue")
    parser.add_argument("--profile-native", action="store_true",
                        help="trace native COLI and PURO request stages and the slowest 1%%")
    parser.add_argument("--native-baseline", type=Path, metavar="EXE",
                        help="compare a previous native executable with the current one in both compiler modes")
    parser.add_argument("--pool", type=int, help="sessions per server")
    parser.add_argument("--connections", nargs="+", type=int, choices=LEVELS)
    parser.add_argument("--cycles", type=int, help="total measured CRUD cycles per sample")
    parser.add_argument("--samples", type=int)
    parser.add_argument("--warmup", type=int, help="untimed cycles per connection")
    parser.add_argument("--timeout", type=int, default=300, help="seconds per client run")
    parser.add_argument("--results", type=Path)
    parser.add_argument("--resume", type=Path, metavar="RUN_DIR",
                        help="verify an interrupted run and continue at its first missing sample")
    parser.add_argument("--build-only", action="store_true", help="build and test without a database")
    args = parser.parse_args()
    saved = {}
    if args.resume:
        if args.build_only:
            parser.error("--resume cannot be used with --build-only")
        saved = json.loads((args.resume / "results.json").read_text())
        args.native = args.native or "native_sha256" in saved
        args.profile_native = args.profile_native or saved.get("profile_native", False)
        if "baseline_sha256" in saved and not args.native_baseline:
            parser.error("Pass --native-baseline EXE again to resume the paired run")
    if args.profile_native:
        if args.native_baseline:
            parser.error("--profile-native and --native-baseline use different builds")
        args.native = True
    if args.results is None:
        folder = "postgres-async-profile" if args.profile_native else "postgres-async"
        args.results = ROOT / "performance/results" / folder
    if args.native_baseline:
        args.native = True
        args.native_baseline = args.native_baseline.resolve()
        if not args.native_baseline.is_file() or not os.access(args.native_baseline, os.X_OK):
            parser.error("Expected an executable --native-baseline file")
        if args.native_baseline == NATIVE_EXE.resolve():
            parser.error("Copy the previous executable outside the build output first")
    rounds = 8 if args.native_baseline or args.profile_native else len(variants_for(args))
    for flag, key, default in [("pool", "pool", 16), ("connections", "connections", LEVELS),
                               ("cycles", "cycles", 4096), ("samples", "rounds", rounds),
                               ("warmup", "warmup_cycles_per_connection", 1)]:
        if getattr(args, flag) is None:
            setattr(args, flag, saved.get(key, default))
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        parser.error("The assembly codec requires Apple Silicon and native ARM64 Python")
    if min(args.pool, args.samples, args.cycles, args.warmup, args.timeout) < 1:
        parser.error("Numeric parameters must be positive")
    if not args.connections or any(n not in LEVELS for n in args.connections):
        parser.error("Invalid connection counts")
    if len(set(args.connections)) != len(args.connections) or any(args.cycles % n for n in args.connections):
        parser.error("Use unique connection counts that divide --cycles evenly")
    if not args.build_only and os.getenv("TODO_DATABASE_URL"):
        parser.error("Unset TODO_DATABASE_URL. This experiment requires a disposable private cluster")
    build(args.native, args.profile_native)
    if not args.build_only:
        ensure_descriptors(max(args.connections), args.pool)
        benchmark(args)


if __name__ == "__main__":
    main()
