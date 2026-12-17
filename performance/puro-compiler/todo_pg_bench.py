"""Measure the Todo PostgreSQL controls with fixed P13 and the frozen P14 launcher."""
import argparse
from contextlib import contextmanager
import gzip
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess as sp
import sys

import lab
import p14_calibrate as fit
from p14_plan import order
import todo_pg_session as session

sys.path.insert(0, str(lab.ROOT / "performance/todo"))
import async_bench as ab
import bench
import latency

c = fit.c
WORK = Path(os.getenv("TODO_P14_WORK", lab.OUT / "todo-p14")).resolve()
OUT = Path(os.getenv("TODO_P14_RESULTS", c.OUT / "todo-p14")).resolve()
BIN = WORK / "files"
COMPILERS = {"fixed": fit.driver(7), "p14": fit.LAUNCH}
MODES = ("hyper", "native-coli", "arm64", "p14", "axum", "puro", "native-puro", "coli")
ENV = dict(session.clean_env(), PG_CONFIG=os.getenv("PG_CONFIG", "pg_config"),
           CARGO_PROFILE_RELEASE_OVERFLOW_CHECKS="true", CARGO_PROFILE_RELEASE_OPT_LEVEL="3",
           CARGO_INCREMENTAL="0")
CARGO = ["--offline", "--release", "--locked", "-j", "4"]


def build_async():
    if (OUT / "artifacts.json").exists():
        raise FileExistsError("Set TODO_P14_RESULTS and TODO_P14_WORK to new directories for a new run")
    BIN.mkdir(parents=True, exist_ok=True)
    records = {}
    for plan, compiler in COMPILERS.items():
        dest = BIN / plan
        dest.mkdir(exist_ok=True)
        records[plan] = {}
        for feature, name in [("host", "todo-async"), ("native", "todo-native")]:
            print("Building", plan, feature, flush=True)
            env = dict(ENV, TODO_CLUST=str(compiler))
            target = WORK / "cargo"
            args = [*CARGO, "--target-dir", target, "--no-default-features", "--features", feature]
            output = sp.check_output(["cargo", "build", *args, "--message-format=json"],
                                     cwd=ab.CRATE, env=env, text=True)
            messages = [json.loads(line) for line in output.splitlines()]
            folder, = [Path(row["out_dir"]) for row in messages
                       if row.get("reason") == "build-script-executed" and
                       "todo-async" in row["package_id"]]
            for file in [target / "release" / name, *folder.iterdir()]:
                if file.suffix in {"", ".cl", ".ll", ".o", ".a"} and file.is_file():
                    key = feature + "/" + file.name
                    path = dest / key
                    path.parent.mkdir(exist_ok=True)
                    shutil.copy2(file, path)
                    records[plan][key] = dict(sha256=lab.sha(path), bytes=path.stat().st_size)
    assert records["fixed"].keys() == records["p14"].keys()
    different = [k for k, v in records["fixed"].items() if v != records["p14"][k]]
    c.save(OUT / "artifacts.json", dict(artifacts=records, differences=different,
                                       compilers={k: lab.sha(p) for k, p in COMPILERS.items()},
                                       selector=lab.sha(fit.SELECT)))
    print("Different artifacts", different)


@contextmanager
def database():
    from secrets import token_hex
    from contextlib import nullcontext
    cluster = nullcontext(c.read(session.READY)) if session.READY.exists() else session.temporary_cluster()
    with cluster as info:
        schema = "p14_" + token_hex(12)
        dsn = (f"host=127.0.0.1 port={int(info['port'])} dbname=postgres user=todo "
               f"connect_timeout=5 sslmode=disable options='-c search_path={schema}'")
        saved = dict(os.environ)
        saved_latency = latency.ENV
        try:
            os.environ.clear()
            os.environ.update(ENV, PGPASSWORD=info["secret"])
            latency.ENV = dict(os.environ)
            settings = ("server_version", "fsync", "synchronous_commit", "full_page_writes",
                        "shared_buffers", "max_connections")
            values = ab.sql(dsn, "SELECT " + ", ".join(f"current_setting('{s}')" for s in settings))
            meta = dict(zip(settings, values.split("|")))
            assert all(meta[k] == "on" for k in settings[1:4])
            ab.sql(dsn, f"CREATE SCHEMA {schema}")
            try:
                assert ab.sql(dsn, "SELECT current_schema()") == schema
                ab.sql(dsn, "CREATE TABLE todo (id integer PRIMARY KEY, title text NOT NULL, done boolean NOT NULL)")
                yield dsn, meta
            finally:
                ab.sql(dsn, f"DROP SCHEMA {schema} CASCADE")
        finally:
            os.environ.clear()
            os.environ.update(saved)
            latency.ENV = saved_latency


def trace(series, num, result):
    path = WORK / "traces" / series / f"{num:03d}.json.gz"
    path.parent.mkdir(parents=True, exist_ok=True)
    data = json.dumps(result, separators=(",", ":")).encode()
    path.write_bytes(gzip.compress(data, compresslevel=1, mtime=0))
    return lab.digest(data)


def concurrent():
    ab.EXE = BIN / "fixed/host/todo-async"
    ab.NATIVE_EXE = BIN / "fixed/native/todo-native"
    launch = BIN / "p14/native/todo-native"
    hashes = c.read(OUT / "artifacts.json")
    for path in [ab.EXE, ab.NATIVE_EXE, launch]:
        plan, typ, name = path.relative_to(BIN).parts
        assert lab.sha(path) == hashes["artifacts"][plan][typ + "/" + name]["sha256"]
    args = argparse.Namespace(live_controls={"p14": launch}, profile_native=False, pool=16,
                              cycles=4096, warmup=1, timeout=240)
    ab.ensure_descriptors(max(ab.LEVELS), args.pool)
    path = OUT / "concurrent.json"
    with database() as (dsn, meta):
        config = dict(pg=meta, host=platform.platform(), cycles=args.cycles, pool=args.pool,
                      warmup=args.warmup, operations=list(ab.STEPS), rounds=len(MODES),
                      artifacts=lab.sha(OUT / "artifacts.json"), levels=list(ab.LEVELS), modes=list(MODES))
        data = c.read(path) if path.exists() else dict(config=config, samples=[])
        assert data["config"] == config
        rows = data["samples"]
        index = 0
        for r in range(1, len(MODES) + 1):
            for count in ab.LEVELS:
                print(f"Round {r}, clients {count}, sample {index+1}", flush=True)
                for pos, name in enumerate(order(MODES, r), 1):
                    sample = dict(round=r, position=pos, variant=name, connections=count)
                    if index < len(rows):
                        assert all(rows[index][k] == v for k, v in sample.items())
                    else:
                        result = ab.measure(dsn, name, count, args)
                        metrics = ab.summarize(result, count, args.cycles)
                        rows.append(dict(**sample, **metrics, trace_sha256=trace("concurrent", index, result)))
                        c.save(path, data)
                    index += 1
        assert index == len(rows) == len(MODES)**2 * len(ab.LEVELS)
        print("Verified", sum(row["requests"] for row in rows), "requests", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("step", choices=("build", "concurrent"))
    args = parser.parse_args()
    assert __debug__ and sys.platform == "darwin" and platform.machine() == "arm64"
    if args.step == "build":
        build_async()
    else:
        concurrent()
