"""Repeat the in-memory Todo experiments with the self-hosted compiler on Apple Silicon."""
import argparse
import os
from pathlib import Path
import platform
import resource
import subprocess as sp
import sys
from statistics import median

import lab
import p14_calibrate as fit
from c9_measure import read, save

sys.path.insert(0, str(lab.ROOT / "performance/todo"))
import backend_bench as backend
import bench
import latency
import socket_bench as pairs
from sustained import steady

WORK = Path(os.environ.get("TODO_MEM_WORK", lab.OUT / "todo-memory")).resolve()
OUT = Path(os.environ.get("TODO_MEM_RESULTS", fit.c.OUT / "todo-memory")).resolve()
DRIVER = fit.driver(7)
SOCKETS = ("native-coli", "native-puro", "hyper", "arm64", "axum", "coli", "puro")
LEVELS = (1, 16, 64, 256, 1024)
CYCLES = 4096
HERE = bench.HERE


def configure():
    assert __debug__ and sys.platform == "darwin" and platform.machine() == "arm64"
    WORK.mkdir(exist_ok=True, parents=True)
    OUT.mkdir(exist_ok=True, parents=True)
    pairs.OUT = backend.OUT = WORK
    pairs.COMPILER = DRIVER
    backend.SOURCE = WORK / "service.cl"
    backend.TRANSPORT = WORK / "transport.o"
    pairs.ENV.update(CARGO_NET_OFFLINE="true", CARGO_BUILD_JOBS="4")
    bench.ENV = backend.CLUST_ENV


def rotation(names, r):
    # Every arm occupies each position twice per cycle, once in each direction.
    offset = (r // 2) % len(names)
    labels = names[offset:] + names[:offset]
    return labels[::-1] if r % 2 else labels


def sockets(long_run=False):
    variants = SOCKETS[:5] if long_run else SOCKETS
    levels = (1024,) if long_run else LEVELS
    cycles = 32768 if long_run else CYCLES

    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    need = 2 * max(LEVELS) + 128
    if soft != resource.RLIM_INFINITY and soft < need:
        resource.setrlimit(resource.RLIMIT_NOFILE, (need, hard))
    host = pairs.build("host", DRIVER, "host")
    native = pairs.build("native", DRIVER, "native")
    path = OUT / ("long.json" if long_run else "sockets.json")
    cfg = dict(**pairs.metadata(None), host_sha256=lab.sha(host), native_sha256=lab.sha(native),
               requests=cycles * 7, levels=list(levels), rounds=20 if long_run else 14,
               warmup_per_stream=7,
               modes=list(variants))
    data = read(path) if path.exists() else dict(config=cfg, samples=[])
    assert data["config"] == cfg
    rows = data["samples"]
    index = 0
    for r in range(cfg["rounds"]):
        for count in levels:
            for pos, name in enumerate(rotation(variants, r)):
                key = dict(variant=name, clients=count, round=r+1, position=pos+1)
                if index < len(rows):
                    assert all(rows[index][k] == v for k, v in key.items())
                else:
                    exe = native if name.startswith("native-") else host
                    metrics = pairs.sample(host, exe, name, count, cycles)
                    rows.append(dict(**key, **metrics))
                    save(path, data)
                index += 1
        print("Socket round", r+1, "samples", index, flush=True)
    assert len(rows) == index
    for count in levels:
        print(count, {n: median(s["rps"] for s in rows if s["variant"] == n and s["clients"] == count)
                      for n in variants}, flush=True)


def longer():
    sockets(long_run=True)


MEMORY = ("coli", "puro", "sync", "direct")
TCP = ("coli", "puro", "sync", "hyper", "axum")


def isolated_binaries(flags):
    # Keep the original delimiter detection, batching and response formatting.
    # Only the two calls that move bytes across the process boundary change.
    io = lab.HERE / "todo_memory_io.c"
    transport = (HERE / "transport.c").read_text()
    asm = (HERE / "direct.s").read_text()
    for op in ("read", "write"):
        assert transport.count("= " + op + "(") == asm.count("bl _" + op) == 1
        transport = transport.replace("= " + op + "(", "= memory_" + op + "(")
        asm = asm.replace("bl _" + op, "bl _memory_" + op)
    transport = ('#include <unistd.h>\nssize_t memory_read(int, void *, size_t);\n'
                 'ssize_t memory_write(int, const void *, size_t);\n' + transport)
    (WORK / "memory.c").write_text(transport)
    (WORK / "memory.s").write_text(asm)
    for src, obj in ((io, "io.o"), (WORK / "memory.c", "memory.o")):
        bench.run([*bench.CLANG, "-c", src, "-o", WORK / obj])
    objects = [WORK / "memory.o", WORK / "io.o"]
    for name in ("coli", "puro"):
        bench.run([*bench.CLANG, WORK / (name + ".ll"), *objects, "-o", WORK / ("cpu-" + name)])
    bench.run([*bench.CLANG, WORK / "memory.s", objects[-1], "-o", WORK / "cpu-direct"])
    rust = [arg for arg in flags if not arg.startswith("-Clink-arg=")]
    bench.run([*rust, *(f"-Clink-arg={obj}" for obj in objects), WORK / "sync.rs",
               "-o", WORK / "cpu-sync"], env=pairs.ENV)


def prepare():
    bench.run([*bench.CLANG, "-c", "transport.c", "-o", backend.TRANSPORT])
    flags = backend.dependencies()
    payload, expected = bench.corpus(2048)
    probes = {}
    for name in ("coli", "puro", "sync"):
        backend.build(name, DRIVER, flags, False)
        exe = WORK / name
        bench.check_errors(exe)
        bench.check_boundaries(exe)
        backend.verify_limit(exe, 4096)
        if name != "sync":
            probes[name] = backend.inspect_ir(name, DRIVER, payload, expected)
    choice = bench.run(backend.clust_cmd(fit.LAUNCH), capture_output=True,
                       env=dict(backend.CLUST_ENV, CLUST_PURO="optimize"))
    assert choice.stderr == b"P14 6\n" and choice.stdout == (WORK / "puro.ll").read_bytes()
    bench.run([*bench.CLANG, "direct.s", "-o", WORK / "direct"])
    isolated_binaries(flags)
    exes = {name: WORK / name for name in MEMORY}
    exes.update({name: WORK / "rust/release" / ("todo-" + name) for name in ("hyper", "axum")})
    data = dict(**pairs.metadata(None), probes=probes, source=lab.sha(HERE / "clust/main.cl"),
                p14_mask=6, p14_ir=lab.digest(choice.stdout), adapter=lab.sha(lab.HERE / "todo_memory_io.c"),
                binaries={name: lab.sha(path) for name, path in exes.items()},
                memory={name: lab.sha(WORK / ("cpu-" + name)) for name in MEMORY})
    save(OUT / "build.json", data)
    return exes


def isolated(exes, scenario, payload, expected):
    src, ref = WORK / "input.http", WORK / "golden.http"
    src.write_bytes(payload)
    # First validate the real application with its unmodified transport.
    for name in MEMORY:
        wire = bench.run([exes[name]], env=backend.BATCH, input=payload, capture_output=True).stdout
        if name == MEMORY[0]:
            bench.validate(wire, expected)
            ref.write_bytes(wire)
        else:
            assert wire == ref.read_bytes()
    cfg = dict(input=lab.sha(src), output=lab.sha(ref), requests=len(expected), rounds=24,
               scenario=scenario, variants=list(MEMORY), build=lab.sha(OUT / "build.json"))
    env = dict(backend.BATCH, TODO_REFERENCE=str(ref))
    samples = []
    for r in range(-1, cfg["rounds"]):
        for pos, name in enumerate(rotation(MEMORY, r)):
            with src.open("rb") as stream:
                raw = bench.run([WORK / ("cpu-" + name)], stdin=stream, env=env, capture_output=True)
            wall, cpu = map(int, raw.stdout.split())
            assert min(wall, cpu) > 0
            if r >= 0:
                samples.append(dict(round=r+1, position=pos+1, variant=name, wall_ns=wall,
                                    cpu_ns=cpu, rps=round(len(expected)*1e9/wall)))
    save(OUT / (scenario + ".json"), dict(config=cfg, samples=samples))
    print(scenario, len(expected), {name: median(row["rps"] for row in samples if row["variant"] == name)
                                    for name in MEMORY}, flush=True)


def sequential():
    exes = prepare()
    payload, expected = bench.corpus(2048)
    isolated(exes, "crud", payload, expected)
    isolated(exes, "steady", *steady())
    # Include the ordinary stream transport and Rust async HTTP servers as a cross-check.
    replay = backend.replay(exes, payload, expected, 18)
    save(OUT / "replay.json", replay)


def tcp():
    cfg = read(OUT / "build.json")
    exes = {name: WORK / name if name in MEMORY else WORK / "rust/release" / ("todo-" + name)
            for name in TCP}
    assert all(lab.sha(path) == cfg["binaries"][name] for name, path in exes.items())
    payload, expected = bench.corpus(2048)
    frames = list(latency.split_requests(payload))
    data = dict(config=dict(variants=list(TCP), input=lab.digest(payload), rounds=10,
                            warmup=latency.WARMUP, requests=len(expected)-latency.WARMUP,
                            build=lab.sha(OUT / "build.json")), samples=[])
    latency.ENV = backend.CLUST_ENV
    for r in range(10):
        for pos, name in enumerate(rotation(TCP, r)):
            row = dict(round=r+1, position=pos+1, variant=name)
            latency.measure(name, frames, expected, True, executable=exes[name], metrics=row)
            data["samples"].append(row)
        save(OUT / "tcp.json", data)
        print("TCP round", r+1, flush=True)


def summarize():
    import csv
    from c9_summary import interval

    build = read(OUT / "build.json")
    assert build["p14_ir"] == build["probes"]["puro"]["ir_sha256"]
    assert build["compiler"] == read(fit.old.OUT / "build.json")["arms"][fit.ARMS[7]]["driver"]
    assert build["source"] == lab.sha(HERE / "clust/main.cl")
    assert build["adapter"] == lab.sha(lab.HERE / "todo_memory_io.c")
    results = []
    total = 0

    def add(test, clients, name, rates, base, n, rss=(), p99=(), cpu=()):
        nonlocal total
        assert all(x > 0 for x in rates)
        delta, low, high = interval(rates, base)
        results.append(dict(test=test, clients=clients, mode=name, rounds=len(rates), requests=n,
                            median_rps=round(median(rates), 2),
                            median_ns_per_request=round(median(1e9 / x for x in rates), 2)
                            if test in ("crud", "steady") else "",
                            median_p99_us=round(median(p99), 3) if p99 else "",
                            median_peak_mib=round(median(rss) / 2**20, 3) if rss else "",
                            median_process_cpu_ms=round(median(cpu), 3) if cpu else "",
                            vs_coli_pct=round(100*(delta-1), 3),
                            low_pct=round(100*(low-1), 3), high_pct=round(100*(high-1), 3)))
        total += len(rates)*n

    for test, names, levels, rounds, n in (
        ("crud", MEMORY, (0,), 24, 10496), ("steady", MEMORY, (0,), 24, 98832),
        ("sockets", SOCKETS, LEVELS, 14, 4096*7), ("long", SOCKETS[:5], (1024,), 20, 32768*7),
        ("tcp", TCP, (1,), 10, 10414)
    ):
        data = read(OUT / (test + ".json"))
        cfg, rows = data["config"], data["samples"]
        assert cfg["rounds"] == rounds and cfg["requests"] == n
        if test in ("sockets", "long"):
            assert cfg["compiler"] == build["compiler"] and cfg["warmup_per_stream"] == 7
        else:
            assert cfg["build"] == lab.sha(OUT / "build.json")
        keys = [(r+1, num, pos+1, name) for r in range(rounds) for num in levels
                for pos, name in enumerate(rotation(names, r))]
        assert keys == [(s["round"], s.get("clients", levels[0]), s["position"], s["variant"]) for s in rows]
        for num in levels:
            groups = {name: [s for s in rows if s["variant"] == name and s.get("clients", num) == num]
                      for name in names}
            rates = {}
            for name, group in groups.items():
                if test == "tcp":
                    assert all(s["requests"] == n for s in group)
                    rates[name] = [s["requests_per_second"] for s in group]
                else:
                    field = "elapsed_ns" if num else "wall_ns"
                    rates[name] = [n*1e9/s[field] for s in group]
                    assert [round(x) for x in rates[name]] == [s["rps"] for s in group]
            for name, group in groups.items():
                if num:
                    assert all(0 < s["p50_us"] <= s["p95_us"] <= s["p99_us"] for s in group)
                add(test, num, name, rates[name], rates[names[0]], n,
                    [s["peak_rss_bytes"] for s in group] if num else [],
                    [s["p99_us"] for s in group] if num else [],
                    [s["server_cpu_ms"] if num else s["cpu_ns"]/1e6 for s in group])
    replay = read(OUT / "replay.json")
    assert replay["input_sha256"] == read(OUT / "crud.json")["config"]["input"]
    assert {replay["output_sha256"][n] for n in MEMORY} == {read(OUT / "crud.json")["config"]["output"]}
    n = replay["requests"]
    base = [n*1e3/s["ms"] for s in replay["samples"]["coli"]]
    for name, group in replay["samples"].items():
        assert len(group) == 18 and n == 10496
        add("replay", 0, name, [n*1e3/s["ms"] for s in group], base, n,
            [s["peak_rss_bytes"] for s in group])
    with (OUT / "summary.csv").open("w", newline="") as stream:
        writer = csv.DictWriter(stream, fieldnames=list(results[0]), lineterminator="\n")
        writer.writeheader()
        writer.writerows(results)
    print("Verified", total, "timed requests")


if __name__ == "__main__":
    assert __debug__
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("step", choices=("sockets", "longer", "sequential", "tcp", "summarize", "all"))
    step = parser.parse_args().step
    if step != "summarize":
        configure()
        if step in ("all", "sequential") and (OUT / "build.json").exists():
            parser.error("Choose a fresh TODO_MEM_RESULTS directory to preserve previous runs")
    for action in (sockets, longer, sequential, tcp, summarize):
        if step in (action.__name__, "all"):
            action()
