"""Time one Todo server at a time with prebuilt dependencies. Darwin reports RSS in bytes."""
import argparse
from contextlib import contextmanager
import platform
import shutil
import subprocess as sp
import sys

import p13_measure
from todo_pg_bench import (ab, bench, BIN, c, CARGO, database, ENV, fit, lab, latency, order,
                           OUT, trace, WORK)

SINGLE = WORK / "single"
TODO = bench.HERE
SEQ = SINGLE / "sequential"
SOURCES = {"async": BIN / "fixed/native/nativePuro.cl", "sequential": SEQ / "service.cl"}
ARMS = ("hyper", "native-coli", "arm64", "native-puro", "p14", "pair")
EMIT = ("native-puro", "native-coli", "pair", "p14", "direct", "base", "c8", "rust-host")
DRIVERS = {"pair": fit.driver(3), "native-puro": fit.driver(7), "native-coli": fit.driver(7),
           "p14": fit.LAUNCH, "direct": fit.driver(6), "base": fit.driver(0),
           "c8": c.BINS[c.ON], "rust-host": lab.HOST}
OUTPUT = SINGLE / "server"
FLAGS = ["--edition=2021", "-Copt-level=3", "-Ccodegen-units=16", "-Coverflow-checks=yes",
         "--crate-name", "todo", "-A", "warnings"]
FIELDS = ["wall_ns", "peak_rss_bytes", "user_ns", "system_ns"]


def rust_args(rustc, folder, deps, feature, pg):
    # Cargo can put each package in its own output directory or share deps/.
    files = [p for p in (folder / "release").rglob("lib*") if p.suffix in (".rlib", ".dylib")]
    assert files
    args = [rustc, *FLAGS, "--cfg", f'feature="{feature}"', "-L", "native=" + pg, "-l", "pq"]
    for dep in deps.split():
        path, = [f for f in files if f.name.startswith(f"lib{dep}-") and f.suffix == ".rlib"]
        args.extend(["--extern", f"{dep}={path}"])
    for directory in sorted({p.parent for p in files}):
        args.extend(["-L", f"dependency={directory}"])
    return args


def cut(text, begin, end, replacement=""):
    start = text.index(begin)
    return text[:start] + replacement + text[text.index(end, start + len(begin)):]


def prepare_sources():
    # Keep one dispatch arm per server. No database or protocol code is replaced.
    src = ab.CRATE / "src"
    for name in ("hyper", "arm64", "native-coli", "native-puro"):
        dest = SINGLE / name
        dest.mkdir(exist_ok=True, parents=True)
        shutil.copyfile(src / "pg.rs", dest / "pg.rs")
        if name.startswith("native"):
            (dest / "native").mkdir(exist_ok=True)
            shutil.copyfile(src / "native.rs", dest / "main.rs")
            text = (src / "native/http.rs").read_text()
            if name == "native-coli":
                text = cut(text, '            "native-puro" =>', "            _ => panic!")
            else:
                text = cut(text, '            "native-coli" =>', '            "native-puro" =>')
            (dest / "native/http.rs").write_text(text)
            continue
        shutil.copyfile(src / "db.rs", dest / "db.rs")
        text = (src / "main.rs").read_text().replace("mod load;", "")
        text = cut(text, "async fn axum_route(", "#[derive(Clone)]\nenum Server")
        text = text.replace("    Axum(Router),", "")
        text = cut(text, '            "axum" =>', "            _ => panic!",
                   next(line for line in text.splitlines() if f'"{name}" => Self::Hyper' in line) + "\n")
        text = cut(text, "            Self::Axum(app)", "            Self::Hyper(store, codec)")
        text = cut(text, '    if command == "load"', '    assert_eq!(command, "serve")')
        (dest / "main.rs").write_text(text)
        codec = (src / "codec.rs").read_text()
        for kind in ("Coli", "Puro", "Arm64"):
            if name != kind.lower():
                codec = codec.replace(f"Self::{kind} => {kind.lower()}_codec,", f"Self::{kind} => unreachable!(),")
        (dest / "codec.rs").write_text(codec)
    seq = (TODO / "clust/main.cl").read_text()
    seq = seq[:seq.index("// A record holds")] + (TODO / "clust/postgres.cl").read_text() + "\n" + seq[seq.index("fn read_header"):]
    SOURCES["sequential"].write_text(seq)
    assert seq.encode() == (lab.OUT / "assembled/postgres.cl").read_bytes()
    assert lab.sha(SOURCES["async"]) == lab.sha(lab.OUT / "assembled/native-http.cl")


def prepare():
    SEQ.mkdir(exist_ok=True, parents=True)
    # LLVM records the source path, so emit at exactly the Cargo source location.
    source, = (WORK / "cargo/release").rglob("nativePuro.cl")
    SOURCES["async"] = source
    prepare_sources()
    pg = ab.pg_path("--libdir")
    for name in ("transport", "postgres"):
        sp.run([*bench.CLANG, "-I", ab.pg_path("--includedir"), "-c", TODO / (name + ".c"),
                "-o", SEQ / (name + ".o")], env=ENV, check=True)
    seq_cargo = WORK / "seq-cargo"
    sp.run(["cargo", "build", *CARGO, "--bin", "todo-hyper", "--features", "postgres",
            "--target-dir", seq_cargo], cwd=TODO / "axum", env=ENV, check=True)
    rustc = sp.check_output(["rustup", "which", "rustc"], text=True).strip()
    http = "http_body_util hyper hyper_util serde serde_json tokio"
    return dict(pg=pg, host=rust_args(rustc, WORK / "cargo", http + " axum", "host", pg),
                native=rust_args(rustc, WORK / "cargo", "clust_runtime", "native", pg),
                sequential=rust_args(rustc, seq_cargo, http, "postgres", pg))


def timed(argv, env=ENV, expected=None):
    metrics, outcome, stdout, stderr = c.run(argv, env, cwd=TODO, capture=True)
    assert not outcome[0] and (expected is None or expected == stderr), (argv[0], stderr[:1600])
    return dict(zip(FIELDS, metrics)), stdout


def emit(source, name):
    mode = "off" if name == "native-coli" else "optimize"
    env = dict(ENV, CLUST_PURO=mode, CLUST_RUSTC="/missing", CLUST_CARGO="/missing")
    tag = b"P14 6\n" if name == "p14" else b""
    metrics, ir = timed([DRIVERS[name], "emit-llvm", source, *fit.b.FLAGS], env, tag)
    assert (b"bytes.fast:" in ir) == (mode == "optimize")
    return metrics, ir


def build_one(kind, label, commands):
    OUTPUT.unlink(missing_ok=True)
    phases = {}
    obj = SINGLE / "service.o"
    obj.unlink(missing_ok=True)
    ll = SINGLE / "service.ll"
    ll.unlink(missing_ok=True)
    name = "native-puro" if label in ("p14", "pair") else label
    if name.startswith("native"):
        source = SOURCES[kind]
        if kind == "async":
            source = source.with_name("nativeColi.cl" if name == "native-coli" else "nativePuro.cl")
        phases["emit"], ir = emit(source, label)
        ll.write_bytes(ir)
        if kind == "async":
            assert lab.sha(ll) == lab.sha(source.with_suffix(".ll"))
    if kind == "sequential":
        if name == "hyper":
            cmd = [*commands[kind], TODO / "axum/src/hyper_server.rs", "-Clink-arg=" + str(SEQ / "postgres.o")]
        else:
            cmd = [*bench.CLANG, TODO / "postgres_arm64.s" if name == "arm64" else ll,
                   SEQ / "transport.o", SEQ / "postgres.o", "-L", commands["pg"], "-lpq"]
    else:
        cmd = [*commands["native" if name.startswith("native") else "host"], SINGLE / name / "main.rs"]
        if name != "hyper":
            source = ab.CRATE / "codec.s" if name == "arm64" else ll
            phases["object"], _ = timed([*bench.CLANG, "-c", source, "-o", obj])
            cmd += ["-Clink-arg=" + str(obj)]
    phases["link"], _ = timed([*cmd, "-o", OUTPUT])
    data = {field: (max if field == "peak_rss_bytes" else sum)(p[field] for p in phases.values())
            for field in FIELDS}
    return dict(**data, phases=phases, sha256=lab.sha(OUTPUT), bytes=OUTPUT.stat().st_size)


def chosen():
    record = c.read(fit.OUT / "model.json")
    assert record["launcher"] == lab.sha(fit.LAUNCH)
    for source in [*SOURCES.values(), SOURCES["async"].with_name("nativeColi.cl"), BIN / "fixed/host/puro.cl"]:
        assert fit.choose(source.read_bytes(), record["model"]) == 6
    return record["model"]["fixed"]


def diagnostics():
    rows = {}
    for kind, source in SOURCES.items():
        rows[kind] = {}
        for mask in (0, 3, 6, 7):
            _, obs, _, stderr = c.run([fit.old.folder(mask) / "windows", "emit-llvm",
                                        source, *fit.b.FLAGS], c.env("optimize"), cwd=TODO, capture=True)
            assert obs[0] == 0
            stats = p13_measure.decode(mask, kind + "/emit-llvm", stderr)
            rows[kind][fit.ARMS[mask]] = dict(**stats, sha256=obs[1])
    return rows


def compile_all():
    if (OUT / "compilation.json").exists():
        raise FileExistsError("Use new result and work directories for a new run")
    commands = prepare()
    meta = dict(host=platform.platform(), rust=sp.check_output(["rustc", "-V"], text=True).strip(),
                clang=sp.check_output(["clang", "--version"], text=True).splitlines()[0],
                revision=lab.git("rev-parse", "HEAD").decode().strip(),
                cargo=CARGO, rust_flags=FLAGS, clust_flags=fit.b.FLAGS, fixed=chosen(),
                compilers={name: lab.sha(path) for name, path in DRIVERS.items()},
                selector=lab.sha(fit.SELECT), model=lab.sha(fit.OUT / "model.json"),
                sources={k: lab.sha(v) for k, v in SOURCES.items()},
                adapters={str(p.relative_to(SINGLE)): lab.sha(p) for p in SINGLE.rglob("*.rs")},
                diagnostics=diagnostics())
    data = dict(config=meta, samples=[])
    for action, labels, rounds in (("emit", EMIT, 16), ("build", ARMS, 12)):
        for kind in SOURCES:
            verified = {}
            print("Timing", kind, action, flush=True)
            for r in range(rounds + 1):
                for pos, name in enumerate(order(labels, r), 1):
                    if action == "emit":
                        metrics, ir = emit(SOURCES[kind], name)
                        result = dict(**metrics, sha256=lab.digest(ir), bytes=len(ir))
                        if name != "native-coli":
                            assert result["sha256"] == meta["diagnostics"][kind][fit.ARMS[7]]["sha256"]
                    else:
                        result = build_one(kind, name, commands)
                        if not r:
                            dest = BIN / kind
                            dest.mkdir(exist_ok=True)
                            shutil.copy2(OUTPUT, dest / name)
                    key = "native-puro" if name in {"pair", "p14"} else name
                    assert verified.setdefault(key, result["sha256"]) == result["sha256"], (kind, name, r)
                    if r:
                        data["samples"].append(dict(action=action, kind=kind, round=r, position=pos,
                                                    variant=name, **result))
                print("Round", r, flush=True)
                c.save(OUT / "compilation.json", data)


STRESS = ("hyper", "native-coli", "arm64", "native-puro", "p14")


def stress_order(r):
    # All rotations and their reversals balance both position and pair order for five arms.
    n = len(STRESS)
    shift = (r - 1) // 2
    labels = STRESS[shift:] + STRESS[:shift]
    assert 1 <= r <= n * 2
    return labels if r % 2 else labels[::-1]


@contextmanager
def servers():
    ab.EXE = BIN / "fixed/host/todo-async"
    original = ab.server_command

    def single(name, args, connections=None):
        cmd = original(name, args, connections)
        return [BIN / "async" / name, *cmd[1:]]

    ab.server_command = single
    try:
        yield
    finally:
        ab.server_command = original


def options(cycles):
    return argparse.Namespace(live_controls={k: BIN / "async" / k for k in ("p14", "pair")},
                              profile_native=False, pool=16, cycles=cycles, warmup=1, timeout=240)


def validate_async(dsn):
    with servers():
        return {name: ab.summarize(ab.measure(dsn, name, 16, options(128)), 16, 128)["requests"]
                for name in ARMS}


def stress():
    count = 1024
    args = options(32768)
    ab.ensure_descriptors(count, args.pool)
    path = OUT / "stress.json"
    builds = c.read(OUT / "compilation.json")["samples"]
    for name in STRESS:
        hashes = [row["sha256"] for row in builds if row["kind"] == "async" and
                  row["variant"] == name and row["action"] == "build"]
        assert hashes == [lab.sha(BIN / "async" / name)] * 12
    assert lab.sha(BIN / "fixed/host/todo-async") == c.read(
        OUT / "artifacts.json")["artifacts"]["fixed"]["host/todo-async"]["sha256"]
    with database() as (dsn, meta), servers():
        config = dict(pg=meta, host=platform.platform(), cycles=args.cycles, pool=args.pool,
                      warmup=args.warmup, operations=list(ab.STEPS), rounds=10,
                      compilation=lab.sha(OUT / "compilation.json"), levels=[count], modes=list(STRESS))
        data = c.read(path) if path.exists() else dict(config=config, samples=[])
        assert data["config"] == config
        rows = data["samples"]
        index = 0
        for r in range(1, 11):
            for pos, name in enumerate(stress_order(r), 1):
                sample = dict(round=r, position=pos, variant=name, connections=count)
                if index < len(rows):
                    assert all(rows[index][k] == v for k, v in sample.items())
                else:
                    result = ab.measure(dsn, name, count, args)
                    metrics = ab.summarize(result, count, args.cycles)
                    rows.append(dict(**sample, **metrics, trace_sha256=trace("stress", index, result)))
                    c.save(path, data)
                    print(r, name, metrics["requests_per_second"], flush=True)
                index += 1
        assert index == len(rows) == 50
        print("Verified", sum(row["requests"] for row in rows), "requests", flush=True)


def sequential():
    if (OUT / "sequential.json").exists():
        raise FileExistsError("Use a new result directory for a new run")
    builds = c.read(OUT / "compilation.json")["samples"]
    for kind in SOURCES:
        for name in ARMS:
            hashes = [row["sha256"] for row in builds if row["kind"] == kind and
                      row["variant"] == name and row["action"] == "build"]
            assert hashes == [lab.sha(BIN / kind / name)] * 12
    payload, expected = bench.corpus(2048)
    requests = list(latency.split_requests(payload))
    with database() as (dsn, meta):
        checks = validate_async(dsn)
        data = dict(config=dict(pg=meta, corpus=lab.digest(payload), requests=len(requests) - latency.WARMUP,
                                warmup=latency.WARMUP, connections=1, rounds=12,
                                async_smoke_requests=checks), samples=[])
        for r in range(1, 13):
            for pos, name in enumerate(order(ARMS, r), 1):
                row = dict(round=r, position=pos, variant=name)
                sample = latency.measure(name, requests, expected, True, executable=BIN / "sequential" / name,
                                         metrics=row, dsn=dsn)
                assert row["requests"] == data["config"]["requests"]
                row["trace_sha256"] = trace("sequential", len(data["samples"]), sample)
                data["samples"].append(row)
                c.save(OUT / "sequential.json", data)
            print("Round", r, flush=True)


if __name__ == "__main__":
    assert __debug__ and sys.platform == "darwin" and platform.machine() == "arm64"
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("step", choices=("compile", "sequential", "stress", "both"), default="both", nargs="?")
    step = parser.parse_args().step
    if step == "stress":
        stress()
        sys.exit(0)
    if step != "sequential":
        compile_all()
    if step != "compile":
        sequential()
