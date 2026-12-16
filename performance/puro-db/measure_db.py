"""Checked native comparisons for the database, disjoint windows and weak edges."""
import argparse
import json
from pathlib import Path
import random
import subprocess
from statistics import median
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "puro-graph"))
import bench as graph
from study import ENV, FLAGS, INPUT, ROOT, command, compile_ir, measure, schedule, sha
from summarize import paired

OUT = ROOT / "target/puro-db"
CASES = {
    "database": {"rust": [], "rust-full": ["--cfg", "full"]},
    "windows": {"rust": []},
    "backedge": {"rust": ["--cfg", "borrow"], "rust-weak": []},
}
SEEDS = (0, 1, INPUT[0], 127, 255)


def reference(case, seed):
    # Evaluate each logical result independently of storage and index traversal.
    x = seed
    if case == "windows":
        sums = []
        for mul, add in ((1664525, 1013904223), (22695477, 1)):
            total = 0
            for _ in range(1048576):
                x = (x * mul + add) & 0xffff_ffff
                total += x
            sums.append(total)
            x = total & 0xffff_ffff
        return f"{sums[0]}\n{sums[1]}\n".encode()

    units = [0] * 32768
    checksum = 0
    for i in range(300001):
        x = (x * 1664525 + 1013904223) & 0xffff_ffff
        checksum += x
        amount = x % 10000 + 1
        if i % 97 == 0:
            if (i // 97) % 3 == 0:
                continue
            amount += 37
        if amount >= 1000 + seed * 9:
            units[(x >> 10) & 32767] += amount
    if case == "backedge":
        return f"{checksum}\n".encode()
    groups = [0] * 256
    for i, total in enumerate(units):
        if (i + seed) % 13:
            groups[(i * 73 + seed) % 256] += total
    ranked = sorted(total * 256 + i for i, total in enumerate(groups))
    digest = sum(i * val for i, val in enumerate(ranked, 1))
    trace = sum(units[(seed + i * 139) % 32768] for i in range(4096))
    return f"{digest}\n{ranked[-1]}\n{trace}\n32768\n".encode()


def check(exe, answers):
    for seed, answer in answers.items():
        p = command([exe], input=bytes([seed]), env=ENV)
        if p.stdout != answer or p.stderr:
            raise ValueError((str(exe), seed, answer, p.stdout, p.stderr))


def probe(d, ir, answers):
    # These synchronous modules own only vectors, arenas and identity nodes.
    # Preserve the zero-initialization contract of the weak registry header.
    hook = d / "probe.c"
    base = graph.PROBE.read_text()
    start = "void *probe_realloc(void *ptr, size_t n) {"
    if start not in base:
        raise ValueError("unexpected allocation probe signature")
    hook.write_text(base.replace(start, start + """
    if (!requests && getenv("PURO_DB_FAIL_FIRST")) return NULL;
""") + """
#include <string.h>
void *probe_calloc(size_t count, size_t width) {
    if (count && width > (size_t)-1 / count) abort();
    size_t bytes = count * width;
    return memset(probe_realloc(NULL, bytes), 0, bytes);
}
""")
    for symbol in ("calloc", "realloc", "free"):
        ir = ir.replace(f"@{symbol}(", f"@probe_{symbol}(")
    ll = d / "probe.ll"
    ll.write_text(ir)
    exe = d / "instrumented"
    command(["clang", "-O3", "-Wno-override-module", ll, hook, "-o", exe])
    p = command([exe], env=ENV, input=INPUT)
    calls, requested, peak, end = map(int, p.stderr.split())
    if end or p.stdout != answers[INPUT[0]]:
        raise ValueError(("probe", end, p.stdout))
    storage = dict(calls=calls, requested=requested, peak=peak, end=end)
    if calls and "%puro.pool" in ir:
        failed = subprocess.run([exe], capture_output=True, input=INPUT, timeout=30,
                                env=dict(ENV, PURO_DB_FAIL_FIRST="1"))
        if failed.returncode != 101 or failed.stdout or b"0 0 0 0" not in failed.stderr.splitlines():
            raise ValueError(("arena failure", failed.returncode, failed.stdout, failed.stderr))
        storage["forced_failure_exit"] = failed.returncode
    return storage


def inspect(d, tool, source, env, answers, sanitize):
    p = command([tool, "emit-llvm", source, *FLAGS],
                env=dict(env, CLUST_PURO_EXPLAIN="1", CLUST_COMPILER_TIMINGS="1"), text=True)
    if any(k in p.stderr for k in ("rejected physical", "emission fallback", "panicked at")):
        raise ValueError(p.stderr[-1000:])
    plans = [s for s in p.stderr.splitlines() if s.startswith("PURO ") and any(
        k in s for k in (" arena,", "connected ", "reserve exactly", "identity slot", "guarded scalar"))]
    if sanitize:
        check(compile_ir(d, p.stdout, asan=True), answers)
    passes = p.stderr.count("Clust compiler: contract pass ")
    return dict(plans=plans, storage=probe(d, p.stdout, answers), asan=sanitize,
                contract_passes=passes)


def report(data):
    for name, result in data["cases"].items():
        samples = result["samples"]
        print(name, "  build ms, run ms, peak MiB, requests, relative time vs current")
        for mode, s in samples.items():
            build = median(x[0] for x in s["build"])
            elapsed = median(x[0] for x in s["run"])
            rss = median(x[1] for x in s["run"]) / 2**20
            ratio = paired(s["run"], samples["current"]["run"])
            print(f"{mode:12} {build:7.2f} {elapsed:7.3f} {rss:6.2f} "
                  f"{s.get('storage', {}).get('calls', '-'):>6} "
                  f"{tuple(round(x, 3) for x in ratio)}", flush=True)


def benchmark(d, name, tools, seed, builds, runs):
    answers = {k: reference(name, k) for k in SEEDS}
    commands, samples = {}, {}
    for mode in [*tools, *CASES[name]]:
        dest = d / f"{name}-{mode}"
        item = samples[mode] = dict(build=[], run=[])
        if mode in tools:
            tool = tools[mode]
            src = HERE / f"{name}.cl"
            env = dict(ENV, CLUST_RUSTC="/missing", CLUST_CARGO="/missing",
                       CLUST_RUNTIME_LIB=str(d / "libclust_runtime.a"),
                       CLUST_PURO="off" if mode == "off" else "optimize")
            item.update(inspect(d, tool, src, env, answers, mode == "current"))
            args = [tool, "build", src, *FLAGS, "-o", dest]
        else:
            src = HERE / f"{name}.rs"
            args, env = [*graph.RUST, *CASES[name][mode], src, "-o", dest], ENV
        item["source"] = sha(src)
        commands[mode] = (dest, args, env)
    rng = random.Random(seed)
    for phase, rounds in (("build", builds), ("run", runs)):
        if phase == "run":
            for dest, _, _ in commands.values():
                check(dest, answers)
        for i, position, mode in schedule(list(commands), rounds, rng):
            dest, args, env = commands[mode]
            if phase == "build":
                dest.unlink(missing_ok=True)
                observed = measure(args, env, b"", None)
                samples[mode]["binary_bytes"] = dest.stat().st_size
            else:
                observed = measure([dest], ENV, INPUT, answers[INPUT[0]])
            if i:
                samples[mode][phase].append([*observed, position])
    return dict(seed=seed, answers={k: v.decode() for k, v in answers.items()}, samples=samples)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, help="Prebuilt release compiler at 94fe487")
    parser.add_argument("--previous", type=Path, help="Optional intermediate field-analysis build")
    parser.add_argument("--builds", type=int, default=10)
    parser.add_argument("--runs", type=int, default=48)
    parser.add_argument("--only", choices=CASES)
    parser.add_argument("--report", type=Path)
    opt = parser.parse_args()
    if opt.report:
        report(json.loads(opt.report.read_text()))
        return
    if min(opt.builds, opt.runs) < 1:
        parser.error("builds and runs must be positive")
    OUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=OUT) as work:
        d = Path(work)
        data = graph.prepare(d, opt.baseline)
        tools = {"off": d / "prototype", "before": d / "stock"}
        if opt.previous:
            data["previous"] = sha(opt.previous)
            tools["previous"] = opt.previous.resolve()
        tools["current"] = d / "prototype"
        data.update(builds=opt.builds, runs=opt.runs, cases={})
        for i, name in enumerate(CASES):
            if opt.only and name != opt.only:
                continue
            data["cases"][name] = benchmark(d, name, tools, 2653+i, opt.builds, opt.runs)
            report({"cases": {name: data["cases"][name]}})
            path = OUT / ((opt.only or "timings") + ".json")
            path.write_text(json.dumps(data, indent=2) + "\n")


if __name__ == "__main__":
    main()
