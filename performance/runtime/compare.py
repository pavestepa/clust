"""Paired native ABI and driver benchmarks on macOS, with raw sample output."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import statistics
import subprocess as sp
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
RT = ROOT / "runtime/clust"
RELEASE = ROOT / "target/release"
COMPILER = RELEASE / "clust"
PROVIDERS = {"rust": RELEASE / "libclust_runtime.a", "clust": RELEASE / "libclust_native_runtime.a"}
TODO = HERE.parent / "todo"
PROJECTS = HERE.parent / "universality"
sys.path[:0] = [str(TODO), str(PROJECTS)]
import bench as todo
import corpus

ENV = {k: v for k, v in os.environ.items() if not k.startswith(("CLUST_", "TODO_"))}
ENV.update(CLUST_WORKERS="4", CLUST_IO_BACKEND="kqueue", TODO_BATCH="1",
           CLUST_CARGO="/missing/cargo", CLUST_RUSTC="/missing/rustc",
           CLUST_RUNTIME_LIB="/missing/runtime.a")
CC = ["clang", "-O3", "-std=c11", "-I", RT, "-Wno-override-module"]
LIBS = ["-pthread", "-ldl", "-lm", "-liconv"]


def timed(cmd, env=ENV, source=None, out=None):
    start = time.perf_counter_ns()
    proc = sp.Popen(cmd, stdin=source, stdout=out, env=env)
    _, status, usage = os.wait4(proc.pid, 0)
    wall = time.perf_counter_ns() - start
    proc.returncode = os.waitstatus_to_exitcode(status)
    if proc.returncode:
        raise RuntimeError((cmd, proc.returncode))
    return dict(wall_ns=wall, cpu_ns=round((usage.ru_utime + usage.ru_stime) * 1e9),
                rss_bytes=usage.ru_maxrss)


def obj(src, output):
    cmd = [COMPILER, "build", src, "--release", "--emit=object", "-o", output]
    return timed(cmd, out=sp.DEVNULL)


def alternating(i):
    return ("rust", "clust") if i % 2 == 0 else ("clust", "rust")


def prepare(work, report, rounds, pg):
    def cc(*args):
        sp.run([*CC, *args], check=True)

    def link(name, *objects, extra=()):
        for provider, archive in PROVIDERS.items():
            cc(*objects, archive, *LIBS, *extra, "-o", work / (name + provider))

    # Compile once per experiment. Both providers receive identical input bytes.
    cc("-c", RT / "tests/drive.c", "-o", work / "drive.o")
    link("drive", work / "drive.o")
    src = (PROJECTS / "kernels.cl").read_text()
    log = (HERE.parent / "logquery/main.cl").read_text()
    functions = log[log.index("fn locate("):log.index("// A value above")]
    (work / "kernels.cl").write_text(src.replace("// LOGQUERY_FUNCTIONS", functions))
    report["kernel_compile"] = obj(work / "kernels.cl", work / "kernels.o")
    cc("-DKERNELS", "-c", RT / "tests/drive.c", "-o", work / "driver.o")
    link("kernels", work / "driver.o", work / "kernels.o")
    corpus.OUT = work
    fixtures, graph = corpus.prepare(HERE.parent / "results/2026-12-26/puro-trials")
    report.update(fixtures=fixtures, graph=graph)
    cases = {}
    for i, (name, count) in enumerate(zip(("yield", "spawn", "nested", "timer", "worker"),
                                          (4000000, 100000, 1500000, 64, 8192))):
        cases[name] = ("drive", count, [str(i), str(count)])
    for i, (name, count) in enumerate(zip(corpus.NAMES, (16000, 16000, 24, 100, 1600))):
        args = ["5", str(count), str(i), work / (name + ".bin"), str(fixtures[name]["expected"])]
        cases[name] = ("kernels", count, args)

    # Match the native non-null handle layout in the reference service.
    cc("-c", HERE / "table.c", "-o", work / "table.o")
    service = work / "libclust_service.rlib"
    sp.run(["rustc", "--edition=2021", "-O", "--crate-type=rlib", "--crate-name=clust_service",
            ROOT / "runtime/service/src/lib.rs", "-o", service], check=True)
    sp.run(["rustc", "--edition=2021", "-O", "--crate-type=staticlib", HERE / "table.rs",
            "--extern", f"clust_service={service}", "-o", work / "service.a"], check=True)
    for name, archive in (("rust", work / "service.a"), ("clust", PROVIDERS["clust"])):
        cc(work / "table.o", archive, *LIBS, "-o", work / ("table" + name))
    for mode, name in enumerate(("dense", "sparse")):
        cases[name] = ("table", 8192 * 3 * 128, [str(mode), "128"])

    # The original synchronous router has no runtime imports. Add one
    # explicit scheduling point per request so both providers execute.
    src = (TODO / "clust/main.cl").read_text()
    src = src.replace("fn main(): i32", "fn main(): async i32").replace(
        "        out.clear();", "        yield_now();\n        out.clear();")
    (work / "todo.cl").write_text(src)
    cc("-c", TODO / "transport.c", "-o", work / "transport.o")
    source, expected = todo.corpus(4096)
    (work / "requests").write_bytes(source)
    cases["todo"] = ("todo", len(expected), [])
    report["build"] = []
    for i in range(-1, rounds):
        build = {"object": obj(work / "todo.cl", work / "todo.o")}
        for key in alternating(i):
            build[key] = timed([*CC, work / "todo.o", work / "transport.o", PROVIDERS[key],
                                *LIBS, "-o", work / ("todo" + key)])
        if i >= 0:
            report["build"].append(build)
    if pg:
        pgsrc = src[:src.index("fn emit_todo")] + (TODO / "clust/postgres.cl").read_text()
        pgsrc += "\n" + src[src.index("fn read_header"):]
        (work / "pg.cl").write_text(pgsrc)
        obj(work / "pg.cl", work / "pg.o")
        include = sp.check_output(["pg_config", "--includedir"], text=True).strip()
        lib = sp.check_output(["pg_config", "--libdir"], text=True).strip()
        cc("-I", include, "-c", TODO / "postgres.c", "-o", work / "postgres.o")
        link("pg", work / "pg.o", work / "transport.o", work / "postgres.o",
             extra=("-L", lib, "-lpq"))
        cases["pg"] = ("pg", len(expected), [])

    # Separate APIs for OS I/O. Preserve the reference example's idle lane.
    sp.run(["cargo", "build", "--release", "--locked", "--offline", "-p", "clust-runtime",
            "--example", "readiness_cost"], cwd=ROOT, check=True)
    (work / "socketrust").symlink_to(RELEASE / "examples/readiness_cost")
    cc(RT / "tests/readiness.c", PROVIDERS["clust"], *LIBS, "-o", work / "socketclust")
    for n in (1, 16, 64):
        cases["socket" + str(n)] = ("socket", 32768, [str(n), "32768"])
    msgs = sp.check_output(["cargo", "build", "--offline", "--release", "--locked",
                            "-p", "clust-runtime", "--message-format=json"], cwd=ROOT)
    dirs = sorted({"-Ldependency=" + str(Path(path).parent) for m in map(json.loads, msgs.splitlines())
                   for path in m.get("filenames", []) if path.endswith(".rlib")})
    sp.run(["rustc", "--edition=2021", "-O", HERE / "file.rs", *dirs, "--extern",
            "clust_runtime=" + str(RELEASE / "libclust_runtime.rlib"), "-o", work / "filerust"],
           check=True)
    cc(HERE / "file.c", PROVIDERS["clust"], *LIBS, "-o", work / "fileclust")
    (work / "block").write_bytes(b"*" * 4096)
    cases["file"] = ("file", 4096, [work / "block", "4096"])
    report["objects"] = {p.name: corpus.digest(p) for p in work.glob("*.o")}
    report["sizes"] = {name: {p: (work / (name + p)).stat().st_size for p in PROVIDERS}
                       for name, _, _ in cases.values()}
    return cases, expected


def run_cases(work, report, rounds, cases, expected):
    for name, (exe, count, args) in cases.items():
        rows = []
        reference = None
        for i in range(-1, rounds):
            for provider in alternating(i):
                cmd = [work / (exe + provider), *args]
                env = ENV if exe != "pg" else dict(ENV, TODO_DATABASE_URL=os.environ["TODO_DATABASE_URL"])
                if exe == "file":
                    env = dict(env, CLUST_WORKERS="1")
                with (work / "requests").open("rb") as src, (work / "out").open("w+b") as out:
                    data = timed(cmd, env, src, out)
                    out.seek(0)
                    output = out.read()
                if exe in ("todo", "pg"):
                    if i < 0:
                        todo.validate(output, expected)
                        if reference is None:
                            reference = hashlib.sha256(output).hexdigest()
                    if hashlib.sha256(output).hexdigest() != reference:
                        raise ValueError(f"{name} response mismatch")
                    ns = data["wall_ns"]
                elif exe == "socket":
                    lanes, total, ns = map(int, output.split(b","))
                    assert total == count and lanes == int(args[0])
                else:
                    ns, _, _ = map(int, output.split())
                if i >= 0:
                    rows.append(dict(provider=provider, round=i, ns=ns, **data))
        def rate(key):
            return count * 1e9 / statistics.median(r["ns"] for r in rows if r["provider"] == key)
        rust, clust = rate("rust"), rate("clust")
        print(f"{name:10} {rust:12,.0f} {clust:12,.0f} {100*(clust/rust-1):+6.1f}%", flush=True)
        result = dict(count=count, samples=rows)
        if reference:
            result["sha256"] = reference
        if exe == "drive":
            # Never include clock probes or sorting in throughput samples.
            result["latency_ns"] = {}
            n = min(count, 100000)
            for provider in PROVIDERS:
                data = sp.check_output([work / (exe + provider), args[0], str(n)],
                                       env=dict(ENV, MEASURE_LATENCY="1"), timeout=30)
                _, p50, p99 = map(int, data.split())
                result["latency_ns"][provider] = [p50, p99]
        report["cases"][name] = result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rounds", type=int, default=9)
    parser.add_argument("--postgres", action="store_true", help="use TODO_DATABASE_URL")
    parser.add_argument("-o", type=Path, default=ROOT / "target/runtime-comparison.json")
    args = parser.parse_args()
    if sys.platform != "darwin" or not __debug__ or args.rounds < 1:
        parser.error("use macOS with assertions enabled and positive rounds")
    if args.postgres and not os.getenv("TODO_DATABASE_URL"):
        parser.error("--postgres needs TODO_DATABASE_URL for a disposable database session")
    report = dict(platform=platform.platform(), rounds=args.rounds, cases={},
                  clang=sp.check_output(["clang", "--version"], text=True).splitlines()[0],
                  rustc=sp.check_output(["rustc", "-V"], text=True).strip(),
                  compiler=corpus.digest(COMPILER),
                  archives={k: dict(bytes=p.stat().st_size, sha256=corpus.digest(p))
                            for k, p in PROVIDERS.items()})
    with tempfile.TemporaryDirectory(prefix="runtime-comparison-") as tmp:
        work = Path(tmp)
        cases, expected = prepare(work, report, args.rounds, args.postgres)
        run_cases(work, report, args.rounds, cases, expected)
    args.o.parent.mkdir(parents=True, exist_ok=True)
    args.o.write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
