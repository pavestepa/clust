#!/usr/bin/env python3
"""Run the checked Todo services over loopback TCP with disposable PostgreSQL."""
import argparse
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess as sp
import sys
import time
import traceback

import async_bench as bench
from bench import ROOT, COMPILER, run
from reports import atomic

OUT = ROOT / "target/todo-live"
PREVIOUS = ROOT / "target/parity/before"
# Only auto-select the exact compiler used for the published socket-pair runs.
PREVIOUS_HASH = "7103ed815d81a03086321956f6b1bc5ff01a2d1ff403b483c542f77099ef4e1d"


def postgres():
    override = os.getenv("PG_CONFIG")
    candidates = [override] if override else [
        shutil.which("pg_config"), *sorted(Path("/opt/homebrew/opt").glob("postgresql*/bin/pg_config"))]
    for config in candidates:
        if not config or not shutil.which(str(config)):
            continue
        config = Path(shutil.which(str(config))).resolve()
        binaries = Path(sp.check_output([config, "--bindir"], text=True).strip())
        if all(os.access(binaries / name, os.X_OK) for name in ("initdb", "postgres", "pg_ctl", "psql")):
            return str(config)
    raise RuntimeError("Set PG_CONFIG to pg_config from a full PostgreSQL server installation")


def configure():
    if platform.system() != "Darwin" or platform.machine() != "arm64" or not __debug__:
        raise RuntimeError("Use native Apple Silicon Python with assertions enabled")
    os.environ["PATH"] += os.pathsep + os.pathsep.join([str(Path.home()/".cargo/bin"), "/opt/homebrew/bin"])
    config = postgres()
    # Do not inherit connection settings, service files or compiler probes.
    for key in list(os.environ):
        if key.startswith(("PG", "TODO_", "CLUST_")):
            del os.environ[key]
    os.environ["PG_CONFIG"] = config
    for tool in ("cargo", "rustc", "clang", "git", config):
        print(sp.check_output([tool, "--version"], text=True).splitlines()[0], flush=True)
    print("PostgreSQL tools", config, flush=True)


def controls(server_env):
    builds = {"native-scratch": {"TODO_PROBE_VECTORS": "scratch"}}
    if PREVIOUS.is_file() and hashlib.sha256(PREVIOUS.read_bytes()).hexdigest() == PREVIOUS_HASH:
        builds["before-puro"] = {"TODO_CLUST": str(PREVIOUS)}
    else:
        print("Previous compiler unavailable. Running the five current controls.", flush=True)
    paths = {}
    for name, options in builds.items():
        target = OUT / "build" / name
        run(["cargo", "build", "--release", "--locked", "--manifest-path",
             bench.CRATE / "Cargo.toml", "--target-dir", target,
             "--no-default-features", "--features", "native"], env=dict(server_env, **options))
        paths[name] = target / "release/todo-native"
    return paths


def options(quick, resume, executables):
    args = argparse.Namespace(native=True, profile_native=False, native_baseline=None,
                              live_controls=executables, results=OUT / "runs", resume=None,
                              pool=16, warmup=1, timeout=300, cycles=64 if quick else 4096,
                              connections=(1, 16) if quick else bench.LEVELS)
    args.samples = 1 if quick else len(bench.variants_for(args))
    if resume:
        latest = max(args.results.glob("*/results.json"), default=None)
        if latest is None:
            raise RuntimeError("No previous run found. Run again without --resume")
        saved = json.loads(latest.read_text())
        if saved["status"] == "complete":
            raise RuntimeError("Latest run is already complete")
        args.resume = latest.parent
        args.connections, args.samples, args.cycles = saved["connections"], saved["rounds"], saved["cycles"]
    return args


def verify(directory, args):
    data = json.loads((directory / "results.json").read_text())
    plan = list(bench.schedule(args))
    if data["status"] != "complete" or len(data["samples"]) != len(plan):
        raise ValueError("Incomplete run")
    for row, expected in zip(data["samples"], plan):
        raw = json.loads((directory / expected["raw"]).read_text())
        metrics = bench.summarize(raw, expected["connections"], args.cycles)
        if row != {**expected, **metrics} or metrics["peak_rss_bytes"] <= 0:
            raise ValueError(f"Invalid sample {expected['raw']}")
    return len(plan)


@contextmanager
def logged(path):
    # Keep compiler diagnostics, child output and benchmark progress together.
    with sp.Popen(["tee", "-i", "-a", str(path)], stdin=sp.PIPE) as tee:
        saved = [os.dup(fd) for fd in (1, 2)]
        try:
            for fd in (1, 2):
                os.dup2(tee.stdin.fileno(), fd)
            yield
        finally:
            sys.stdout.flush()
            sys.stderr.flush()
            for fd, original in enumerate(saved, 1):
                os.dup2(original, fd)
                os.close(original)


def execute(cli):
    configure()
    server_env = dict(os.environ, CARGO_PROFILE_RELEASE_OVERFLOW_CHECKS="true",
                      CARGO_PROFILE_RELEASE_OPT_LEVEL="3", CARGO_INCREMENTAL="0")
    bench.build(native=True, server_env=server_env)
    args = options(cli.quick, cli.resume, controls(server_env))
    bench.ensure_descriptors(max(args.connections), args.pool)
    binaries = [bench.NATIVE_EXE, *args.live_controls.values()]
    if len({hashlib.sha256(path.read_bytes()).digest() for path in binaries}) != len(binaries):
        raise RuntimeError("The live controls must use distinct executables")
    print("Clust SHA-256", hashlib.sha256(COMPILER.read_bytes()).hexdigest(), flush=True)
    print("Variants", ", ".join(bench.variants_for(args)), flush=True)
    print("Planned samples", len(list(bench.schedule(args))), flush=True)
    if cli.check:
        print("Builds and offline tests passed. No database or listener started.")
        return
    directory = bench.benchmark(args)
    count = verify(directory, args)
    atomic(OUT / "latest.txt", directory.name + "\n")
    print(f"Verified {count} samples in {directory}", flush=True)
    print((directory / "summary.md").read_text(), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--check", action="store_true", help="build and test without network or database")
    modes.add_argument("--quick", action="store_true", help="short functional run at 1 and 16 connections")
    modes.add_argument("--resume", action="store_true", help="continue the latest interrupted run")
    cli = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    path = OUT / f"{'check' if cli.check else 'live'}-{time.time_ns()}.log"
    print("Log", path, flush=True)
    with logged(path):
        try:
            execute(cli)
        except KeyboardInterrupt:
            print("Interrupted. Use --resume if measurements had started.", file=sys.stderr)
            return 130
        except Exception:
            traceback.print_exc()
            print(f"Run failed. See {path}", file=sys.stderr)
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
