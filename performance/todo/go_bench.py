"""Compare Go with the three Todo PostgreSQL servers in the Clust README."""
import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path
import platform
import statistics
import subprocess as sp
import sys
import tempfile
from unittest.mock import patch

import async_bench as ab
from bench import HERE, ROOT
from reports import atomic

sys.path.insert(0, str(ROOT / "performance/puro-compiler"))
from todo_pg_session import clean_env, temporary_cluster

HISTORY = ROOT / "performance/results/2026-12-17/puro-compiler/todo-p14"
ARCHIVE = ROOT / "target/puro-compiler/todo-p14/files"
LABELS = {"native-puro": "Clust PURO", "native-coli": "Clust COLI",
          "hyper": "Rust Hyper + Serde", "go": "Go net/http + encoding/json"}
MODES = ("hyper", "native-coli", "go", "native-puro")
CONNECTIONS = 1024
CYCLES = 32768
ROUNDS = 10
POOL = 16


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def archived():
    """Never silently substitute a different build for an original executable."""
    client = ARCHIVE / "fixed/host/todo-async"
    servers = {k: ARCHIVE / "async" / k for k in MODES if k != "go"}
    builds = json.loads((HISTORY / "compilation.json").read_text())["samples"]
    artifacts = json.loads((HISTORY / "artifacts.json").read_text())["artifacts"]["fixed"]
    if digest(client) != artifacts["host/todo-async"]["sha256"]:
        raise ValueError("Archived client checksum mismatch")
    for mode, path in servers.items():
        expected = [r["sha256"] for r in builds if r["kind"] == "async"
                    and r["action"] == "build" and r["variant"] == mode]
        if expected != [digest(path)] * 12:
            raise ValueError(f"Archived {mode} checksum mismatch")
    return client, servers


def current():
    env = dict(os.environ, CARGO_PROFILE_RELEASE_OVERFLOW_CHECKS="true",
               CARGO_PROFILE_RELEASE_OPT_LEVEL="3", CARGO_INCREMENTAL="0")
    ab.build(native=True, server_env=env)
    return ab.EXE, {"hyper": ab.EXE, "native-coli": ab.NATIVE_EXE, "native-puro": ab.NATIVE_EXE}


def build_go(work):
    env = dict(os.environ, CGO_ENABLED="1", GOWORK="off", GOTOOLCHAIN="local",
               CGO_CFLAGS="-O3 -I" + ab.pg_path("--includedir"),
               CGO_LDFLAGS="-L" + ab.pg_path("--libdir") + " -lpq")
    binary = work / "todo-go"
    for cmd in (["go", "test", "-count=1", "."], ["go", "build", "-trimpath", "-o", binary, "."]):
        sp.run(cmd, check=True, env=env, cwd=HERE / "go")
    return binary


def order(index):
    # Reverse every other round. Each server precedes each other server five times.
    shift = (index // 2) % len(MODES)
    names = MODES[shift:] + MODES[:shift]
    return names if index % 2 == 0 else names[::-1]


def sample(dsn, name, connections, cycles):
    args = argparse.Namespace(pool=POOL, profile_native=False, warmup=1, timeout=240, cycles=cycles)
    raw = ab.measure(dsn, name, connections, args)
    metrics = ab.summarize(raw, connections, cycles)
    if metrics["requests"] != cycles * len(ab.STEPS) or metrics["peak_rss_bytes"] <= 0:
        raise ValueError("Invalid sample")
    return raw, metrics


def report(rows):
    lines = ["| Server | Requests/s | p50 ms | p99 ms | Peak RSS MiB |",
             "| --- | ---: | ---: | ---: | ---: |"]
    for name, label in LABELS.items():
        group = [r for r in rows if r["variant"] == name]
        if [r["round"] for r in group] != list(range(1, ROUNDS + 1)):
            raise ValueError(f"Incomplete series for {name}")
        def med(key):
            return statistics.median(r[key] for r in group)
        lines.append(f"| {label} | {med('requests_per_second'):,.0f} | {med('p50_us')/1000:.2f} | "
                     f"{med('p99_us')/1000:.2f} | {med('peak_rss_bytes')/2**20:.2f} |")
    puro = [r for r in rows if r["variant"] == "native-puro"]
    lines.append("")
    for variant in ("go", "hyper", "native-coli"):
        other = [r for r in rows if r["variant"] == variant]
        def delta(key):
            return statistics.median(100 * (p[key] / b[key] - 1) for p, b in zip(puro, other))
        lines.append(f"- PURO vs {LABELS[variant]} (paired medians) "
                     f"{delta('requests_per_second'):+.2f}% throughput, "
                     f"{delta('peak_rss_bytes'):+.2f}% peak server RSS.")
    return "\n".join(lines) + "\n"


def run(work, client, servers, source):
    def command(name, args, connections):
        return [servers[name], "serve", str(args.pool), name]

    ab.ensure_descriptors(CONNECTIONS, POOL)
    with temporary_cluster() as info, patch.object(ab, "EXE", client), patch.object(ab, "server_command", command):
        os.environ["PGPASSWORD"] = info["secret"]
        dsn = (f"host=127.0.0.1 port={info['port']} dbname=postgres user=todo "
               "connect_timeout=5 sslmode=disable")
        keys = ("server_version", "fsync", "synchronous_commit", "full_page_writes",
                "shared_buffers", "max_connections")
        settings = ab.sql(dsn, "SELECT " + ", ".join(f"current_setting('{s}')" for s in keys))
        pg = dict(zip(keys, settings.split("|")))
        if any(pg[key] != "on" for key in keys[1:4]):
            raise ValueError("PostgreSQL durability settings do not match")
        ab.sql(dsn, "CREATE TABLE todo (id integer PRIMARY KEY, title text NOT NULL, done boolean NOT NULL)")
        config = dict(host=platform.platform(), postgres=pg, binaries=source, client=digest(client),
                      servers={k:digest(v) for k,v in servers.items()}, gomaxprocs=1,
                      go=sp.check_output(["go", "version"], text=True).strip(),
                      pool=POOL, connections=CONNECTIONS, rounds=ROUNDS, cycles=CYCLES,
                      warmup_cycles_per_connection=1, operations=list(ab.STEPS))
        for name in MODES:
            print("Smoke test", name, flush=True)
            sample(dsn, name, 16, 128)
        rows = []
        data = dict(config=config, status="running", samples=rows)
        for index in range(ROUNDS):
            for position, name in enumerate(order(index), 1):
                raw, metrics = sample(dsn, name, CONNECTIONS, CYCLES)
                trace = work / f"{index+1:02d}-{name}.json.gz"
                trace.write_bytes(gzip.compress(json.dumps(raw, separators=(",", ":")).encode(),
                                                compresslevel=1, mtime=0))
                rows.append(dict(round=index+1, position=position, variant=name, **metrics,
                                 trace=trace.name, sha256=digest(trace)))
                atomic(work / "results.json", json.dumps(data, indent=2) + "\n")
                print(index+1, name, metrics["requests_per_second"], "req/s", flush=True)
    for row in rows:
        path = work / row["trace"]
        raw = json.loads(gzip.decompress(path.read_bytes()))
        metrics = ab.summarize(raw, CONNECTIONS, CYCLES)
        if digest(path) != row["sha256"] or any(row[k] != v for k,v in metrics.items()):
            raise ValueError(f"Invalid trace {path}")
    table = report(rows)
    total = sum(row["requests"] for row in rows)
    text = (f"# Todo PostgreSQL with Go\n\n{source}. Medians from {ROUNDS} rounds at "
            f"{CONNECTIONS:,} persistent HTTP connections and {POOL} database sessions. "
            f"{total:,} verified timed requests. Peak RSS covers the server only.\n\n" + table)
    data["status"] = "complete"
    atomic(work / "results.json", json.dumps(data, indent=2) + "\n")
    atomic(work / "summary.md", text)
    print(text, work / "summary.md", sep="\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--current", action="store_true", help="rebuild the current multi-mode servers")
    parser.add_argument("--check", action="store_true", help="build and test without a listener")
    opts = parser.parse_args()
    if not __debug__ or sys.platform != "darwin" or platform.machine() != "arm64":
        parser.error("Use native macOS arm64 Python with assertions enabled")
    env = dict(clean_env(), PG_CONFIG=os.getenv("PG_CONFIG", "pg_config"), GOMAXPROCS="1")
    with patch.dict(os.environ, env, clear=True):
        base = ROOT / "target/todo-go"
        base.mkdir(parents=True, exist_ok=True)
        work = Path(tempfile.mkdtemp(dir=base, prefix="run-"))
        print("Run directory", work, flush=True)
        go = build_go(work)
        if opts.current:
            client, servers = current()
            source = "Current multi-mode builds"
        else:
            try:
                client, servers = archived()
            except (FileNotFoundError, ValueError) as err:
                parser.error(f"{err}. Use --current to rebuild all three comparison servers")
            source = "Original December 18 single-server builds"
        servers["go"] = go
        if opts.check:
            print(source, "and Go are ready")
            return
        run(work, client, servers, source)


if __name__ == "__main__":
    main()
