"""Measure server processes on private Unix socket pairs, with no database."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import resource
import shutil
import socket
import statistics
import subprocess as sp
import sys
import tempfile
import time

from bench import COMPILER, HERE, ROOT, run

OUT = ROOT / "target/todo-backend"
ENV = {key: value for key, value in os.environ.items()
       if not key.startswith(("CLUST_", "TODO_"))}
ENV.update(CARGO_PROFILE_RELEASE_OVERFLOW_CHECKS="true",
           CARGO_PROFILE_RELEASE_OPT_LEVEL="3", CARGO_INCREMENTAL="0")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def metadata(previous):
    return dict(host=platform.platform(), rust=sp.check_output(["rustc", "-V"], text=True).strip(),
                clang=sp.check_output(["clang", "--version"], text=True).splitlines()[0],
                compiler=digest(COMPILER), previous=digest(previous) if previous else None,
                base=sp.check_output(["git", "rev-parse", "HEAD"], cwd=HERE, text=True).strip())


def build(feature, compiler, name, *, probe=None):
    args = ["cargo", "test", "--release", "--locked", "--no-run", "--message-format=json",
            "--manifest-path", "async_pg/Cargo.toml", "--target-dir", OUT / "pairs",
            "--no-default-features", "--features", feature]
    env = dict(ENV, TODO_CLUST=str(compiler))
    if probe:
        env["TODO_PROBE_VECTORS"] = probe
        args[args.index("--target-dir") + 1] = OUT / "probe-pairs"
    output = run(args, env=env, stdout=sp.PIPE)
    binary, = [m["executable"] for m in map(json.loads, output.stdout.splitlines())
               if m.get("executable") and m["profile"]["test"]]
    # The next build may replace the same Cargo artifact.
    shutil.copy2(binary, OUT / name)
    return OUT / name


def child(exe, test, sockets, variant, cycles, stderr=None):
    fds = tuple(s.fileno() for s in sockets)
    env = dict(ENV, TODO_PAIR_FDS=",".join(map(str, fds)), TODO_PAIR_VARIANT=variant,
               TODO_PAIR_CYCLES=str(cycles))
    return sp.Popen([exe, "--ignored", "--exact", test, "--nocapture", "--test-threads=1"],
                    cwd=HERE, env=env, pass_fds=fds, stdin=sp.DEVNULL, stdout=sp.PIPE, stderr=stderr)


def sample(host, exe, variant, count, cycles, stderr=None, *, per_step=False):
    clients, servers = zip(*(socket.socketpair() for _ in range(count)))
    server = client = None
    try:
        prefix = "tests" if variant.startswith("native-") else "load::tests"
        server = child(exe, prefix + "::socket_server", servers, variant, cycles, stderr)
        client = child(host, "load::tests::socket_client", clients, variant, cycles)
        for endpoint in clients + servers:
            endpoint.close()
        output = client.communicate(timeout=45)[0]
        if client.returncode:
            raise RuntimeError(output)
        deadline = time.monotonic() + 10
        while True:
            pid, status, usage = os.wait4(server.pid, os.WNOHANG)
            if pid:
                break
            if time.monotonic() > deadline:
                raise TimeoutError("server did not stop after EOF")
            time.sleep(.001)
        server.returncode = os.waitstatus_to_exitcode(status)
        log = server.stdout.read()
        if server.returncode or b"1 passed" not in log:
            raise RuntimeError(log)
    finally:
        for endpoint in clients + servers:
            endpoint.close()
        for proc in (client, server):
            if proc:
                if proc.poll() is None:
                    proc.kill()
                    proc.wait()
                proc.stdout.close()
    value = json.loads(output.split(b"SOCKET_SAMPLE ", 1)[1].splitlines()[0])
    rows = value["ns_by_connection"]
    assert len(rows) == count and all(len(row) == 7 * cycles // count for row in rows)
    times = sorted(x for row in rows for x in row)
    quantiles = {f"p{q}_us": times[math.ceil(q * len(times) / 100) - 1] / 1000
                 for q in (50, 95, 99)}
    if per_step:
        by_step = {}
        for index, key in enumerate(("insert", "read", "done", "title", "updated", "delete", "missing")):
            ordered = sorted(x for row in rows for x in row[index::7])
            assert len(ordered) == cycles
            by_step[key] = [ordered[math.ceil(q * cycles / 100) - 1] / 1000 for q in (50, 99)]
        quantiles["step_p50_p99_us"] = by_step
    return dict(elapsed_ns=value["elapsed_ns"], rps=round(len(times)*1e9/value["elapsed_ns"]),
                server_cpu_ms=round((usage.ru_utime + usage.ru_stime)*1000, 3),
                peak_rss_bytes=usage.ru_maxrss, **quantiles)


def allocation_probe(host, previous):
    # All requests, including the first cycle, enter Clust's vector counters.
    report = dict(metadata(previous), requests=7 * 65, connections=1, probes={})
    native = build("native", COMPILER, "probe-native", probe="count")
    variants = {"native-coli": native, "native-puro": native}
    if previous:
        variants["native-before"] = build("native", previous.resolve(), "probe-before", probe="count")
    for name, exe in variants.items():
        variant = "native-puro" if name == "native-before" else name
        with tempfile.TemporaryFile() as output:
            sample(host, exe, variant, 1, 64, output)
            output.seek(0)
            calls, requested, peak, live = map(int, output.read().split())
        assert calls > 0 and live == 0
        report["probes"][name] = dict(calls=calls, requested_bytes=requested,
                                      peak_bytes=peak, live_bytes=live)
    (OUT / "allocations.json").write_text(json.dumps(report, indent=2) + "\n")
    print(report["probes"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--previous", type=Path)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--scratch", action="store_true", help="compare fixed buffer reuse in a test build")
    modes.add_argument("--probe", action="store_true", help="only count Clust vector allocations")
    parser.add_argument("--cycles", type=int, default=4096)
    parser.add_argument("--connections", type=int, nargs="+", default=[1, 16, 64, 256, 1024])
    parser.add_argument("--samples", type=int, default=16)
    args = parser.parse_args()
    if not __debug__ or sys.platform != "darwin" or platform.machine() != "arm64":
        parser.error("Use native macOS arm64 with Python assertions enabled")
    if args.samples < 1 or args.cycles < 1 or any(
            n < 1 or args.cycles % n for n in args.connections):
        parser.error("Require positive counts and cycles divisible by each connection count")
    if resource.getrlimit(resource.RLIMIT_NOFILE)[0] < 2 * max(args.connections) + 32:
        parser.error("Insufficient file descriptors for the requested socket pairs")
    OUT.mkdir(exist_ok=True, parents=True)
    run(["cargo", "build", "--release", "--locked", "-p", "clust", "--bin", "clust"])
    if args.probe:
        return allocation_probe(build("host", COMPILER, "probe-client"), args.previous)
    binaries = {}
    if args.previous:
        binaries["native-before"] = build("native", args.previous.resolve(), "previous-native")
    native = build("native", COMPILER, "current-native")
    host = build("host", COMPILER, "current-host")
    binaries.update({"native-coli": native, "native-puro": native, "hyper": host, "axum": host})
    if args.scratch:
        binaries["native-scratch"] = build("native", COMPILER, "scratch-native", probe="scratch")
    else:
        binaries.update({"coli": host, "puro": host, "arm64": host})
    destination = OUT / ("scratch.json" if args.scratch else "sockets.json")
    names = list(binaries)
    report = dict(metadata(args.previous), requests=7 * args.cycles, warmup_per_stream=7,
                  hashes={name: digest(path) for name, path in binaries.items()},
                  samples=args.samples, levels={})
    for count in args.connections:
        group = report["levels"][count] = {name: [] for name in names}
        for iteration in range(args.samples + 1):
            start = iteration % len(names)
            for position, name in enumerate(names[start:] + names[:start]):
                variant = "native-puro" if name in ("native-before", "native-scratch") else name
                result = sample(host, binaries[name], variant, count, args.cycles, per_step=args.scratch)
                if iteration:
                    group[name].append(dict(position=position, **result))
        print(count, {k: round(statistics.median(r["rps"] for r in v))
                      for k, v in group.items()}, flush=True)
        destination.write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
