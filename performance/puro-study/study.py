"""Reproduce the PURO study on a disposable snapshot. Requires Python 3.9+."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import random
import re
import shutil
import statistics
import subprocess as sp
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "target/puro-study"
BASE = "054240b160e346e7855c24dcaa0455ee4f00df64"
ENV = {k: v for k, v in os.environ.items() if not k.startswith("CLUST_")}
MODES = ("off", "stock", "prototype")
FLAGS = ["--release", "--overflow-checks=on"]
INPUT = b"Q"


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def command(args, **kw):
    p = sp.run(args, capture_output=True, timeout=300, **kw)
    if p.returncode:
        raise RuntimeError((str(args[0]), p.stdout[-500:], p.stderr[-1400:]))
    return p


def toolchains(directory):
    # Both builds use the same path, Rust flags, dependencies and prebuilt runtime.
    lab = directory / "tree"
    lab.mkdir()
    archive = directory / "tree.tar"
    command(["git", "archive", "-o", archive, BASE, "Cargo.toml", "Cargo.lock",
             "cli", "compiler", "runtime", "lsp", "stdlib", "performance/logquery/probe.c"],
            cwd=ROOT)
    command(["tar", "xf", archive], cwd=lab)
    env = dict(ENV, CARGO_TARGET_DIR=str(lab / "target"),
               GIT_CEILING_DIRECTORIES=str(directory))
    release = lab / "target/release"
    for mode in MODES[1:]:
        if mode == "prototype":
            command(["git", "apply", "--no-index", HERE / "prototype.patch"], cwd=lab, env=env)
        command(["cargo", "build", "--release", "--locked", "-p", "clust",
                 "-p", "clust-runtime"], cwd=lab, env=env)
        shutil.copy2(release / "clust", directory / mode)
        runtime = release / "libclust_runtime.a"
        if mode == "stock":
            shutil.copy2(runtime, directory / runtime.name)
        assert sha(runtime) == sha(directory / runtime.name)
    assert sha(directory / "stock") != sha(directory / "prototype")
    return lab / "performance/logquery/probe.c"


def compiler(directory, mode):
    env = dict(ENV, CLUST_RUSTC="/missing", CLUST_CARGO="/missing",
               CLUST_RUNTIME_LIB=str(directory / "libclust_runtime.a"))
    if mode == "off":
        env["CLUST_PURO"] = "off"
    return directory / ("prototype" if mode == "prototype" else "stock"), env


def emit(directory, source, mode, checks="on"):
    exe, env = compiler(directory, mode)
    result = command([exe, "emit-llvm", source, "--release", "--overflow-checks=" + checks],
                     env=dict(env, CLUST_PURO_EXPLAIN="1"), text=True)
    for reason in ("rejected physical", "emission fallback", "panicked at"):
        if reason in result.stderr:
            raise ValueError((source, mode, result.stderr[-500:]))
    decisions = [s for s in result.stderr.splitlines() if s.startswith("PURO ") and
                 any(k in s for k in ("streaming reduction", "compact row", "release copied",
                                      "single field vector", "bounded stack vector"))]
    return result.stdout, decisions


def compile_ir(directory, ir, probe=None, async_case=False, asan=False):
    ll = directory / "case.ll"
    exe = directory / "case"
    args = ["clang", "-O3", "-Wno-override-module", ll]
    if asan:
        # Linking the sanitizer runtime alone leaves hand-written LLVM IR unchecked.
        args += ["-fsanitize=address", "-fno-omit-frame-pointer"]
        ir = re.sub(r"(?m)^(define [^\n]*) \{$", r"\1 sanitize_address {", ir)
    if probe:
        # Only redirect Clust vector storage. Continuation frames allocated
        # through calloc and freed inside the runtime are outside this metric.
        for line in ir.splitlines():
            if "call void @free(" in line and "ptr %data)" not in line:
                raise ValueError("Unexpected non-vector free in instrumented module")
        ir = ir.replace("@realloc(", "@probe_realloc(").replace("@free(", "@probe_free(")
        args.append(probe)
    ll.write_text(ir)
    if asan:
        checked = command([*args, "-S", "-emit-llvm", "-o", "-"])
        assert b"call void @__asan_report_" in checked.stdout
    if async_case:
        args += [directory / "libclust_runtime.a", "-lpthread", "-ldl", "-lm"]
        if sys.platform == "darwin":
            args += ["-liconv"]
    command([*args, "-o", exe])
    return exe


def storage(directory, source, mode, probe, expected, async_case=False, data=INPUT):
    ir, decisions = emit(directory, source, mode)
    exe = compile_ir(directory, ir, probe, async_case)
    result = command([exe], input=data, env=ENV)
    assert result.stdout == expected
    *marks, requests, total, peak, rest = map(int, result.stderr.split())
    assert rest == 0
    return dict(decisions=decisions, snapshots=marks, vector_requests=requests,
                requested=total, peak=peak, final=rest, ir_bytes=len(ir.encode()))


def retention(count, late=False, cancel=False, snapshots=False):
    src = (HERE / "retention.cl").read_text()
    tasks = [f"task{i}" for i in range(count)]
    src = src.replace("let task0 = spawn(request(gate));",
                      "\n    ".join(f"let {t} = spawn(request(gate));" for t in tasks))
    src = src.replace("!= 1", f"!= {count}")
    if late:
        src = src.replace("// LATE_READ", "assert(packet.at(97) == 77);")
    if cancel:
        src = src.replace("gate.edit(x => { x = -1; });", "")
    src = src.replace("assert(task0.join() == 100);",
                      "\n    ".join(f"{t}.cancel();" if cancel else f"assert({t}.join() == 100);"
                                    for t in tasks))
    if snapshots:
        src = src.replace("fn request(", 'extern "C" fn snapshot(): i32;\nfn request(')
        src = src.replace("// MEASURE", "unsafe* { snapshot(); }")
        src = src.replace("    return 0;", "    unsafe* { snapshot(); }\n    return 0;")
    return src


def lookup(apart, split):
    src = (HERE / "lookup.cl").read_text()
    if apart:
        prefix, loop = src.split("    while i < 2097152")
        loop, end = loop.split("    println(total);")
        scan = "    while i < 2097152" + loop
        src = (prefix + scan.replace(" + rows.at(j).6", "") +
               "    j = 857; i = 0;\n" + scan.replace("rows.at(j).1 + ", "") +
               "    println(total);" + end)
    if split:
        a = src.index("    var rows")
        b = src.index("    var i:")
        src = src[:a] + "    var left: Array<u64> = []; var right: Array<u64> = [];\n" + src[b:]
        a, b = src.index("        rows.push"), src.index("        i += 1;")
        src = src[:a] + "        left.push(seed); right.push(seed + x);\n" + src[b:]
        src = src.replace("rows.len()", "left.len()").replace("rows.at(j).1", "left.at(j)")
        src = src.replace("rows.at(j).6", "right.at(j)")
    return src


def nested():
    return (lookup(False, False)
            .replace("(u64,u64,u64,u64,u64,u64,u64,u64)",
                     "(u64,(u64,u64,u64),(u64,(u64,u64)),u64)")
            .replace("(x,seed,seed ^ x,x * 3,x * 5,seed + 11,seed + x,x + 7)",
                     "(x,(seed,seed ^ x,x * 3),(x * 5,(seed + 11,seed + x)),x + 7)")
            .replace("rows.at(j).1 + rows.at(j).6",
                     "(rows.at(j).1).0 + ((rows.at(j).2).1).1"))


def oracle():
    # Simulate the indexed trace, without assuming that it visits every row.
    seed, total = INPUT[0], 19
    values = []
    for i in range(1048576):
        seed = (seed * 1664525 + 1013904223) & 4294967295
        total += seed
        if i < 524288:
            values.append(seed)
    j, checksum = 857, 0
    for _ in range(2097152):
        j = (j * 1664525 + 1013904223) % len(values)
        checksum += 2 * values[j] + j
    line = f"{checksum}\n".encode()
    return dict(fold=f"{total}\n".encode(), lookup=line, nested=line, apart=line, tasks=b"")


def measure(args, env, data, expected, expected_status=0):
    with tempfile.TemporaryFile() as inp, tempfile.TemporaryFile() as out:
        inp.write(data)
        inp.seek(0)
        start = time.perf_counter_ns()
        with sp.Popen(args, env=env, stdin=inp, stdout=out, stderr=sp.PIPE) as p:
            try:
                errors = p.stderr.read()
                _, status, usage = os.wait4(p.pid, 0)
                p.returncode = os.waitstatus_to_exitcode(status)
                elapsed = time.perf_counter_ns() - start
            except BaseException:
                p.kill()
                raise
            out.seek(0)
            stdout = out.read()
            if p.returncode != expected_status or errors or (expected is not None and stdout != expected):
                raise ValueError((str(args[0]), p.returncode, errors[-500:], stdout[:80]))
            return [elapsed / 1e6, usage.ru_maxrss * (1 if sys.platform == "darwin" else 1024)]


def schedule(names, rounds, rng):
    # Shuffle at block boundaries and rotate the starting variant each round.
    for i in range(rounds + 1):
        if i % len(names) == 0:
            order = list(names)
            rng.shuffle(order)
        for pos, name in enumerate(order):
            yield i, pos, name
        order = order[1:] + order[:1]


def benchmark(directory, case, expected, probe, builds, runs, seed):
    modes = list(MODES)
    if case in ("lookup", "apart"):
        modes.append("split")
    if case in ("lookup", "fold"):
        modes.extend(["rust", "rust-compact"])
    if case == "lookup":
        modes.append("rust-tuned")
    samples, commands = {}, {}
    for mode in modes:
        dest = directory / f"{case}-{mode}"
        item = samples[mode] = dict(build=[], run=[])
        if mode.startswith("rust"):
            src = HERE / "reference.rs"
            args = ["rustc", "--edition=2021", "--cfg", case, "-Copt-level=3",
                    "-Coverflow-checks=yes", "-Ccodegen-units=1", src, "-o", dest]
            if mode in ("rust-compact", "rust-tuned"):
                args.extend(["--cfg", "compact"])
            if mode == "rust-tuned":
                args.extend(["--cfg", "tuned"])
            env = ENV
        else:
            src = directory / f"{case}-{'split' if mode == 'split' else 'source'}.cl"
            if case == "tasks":
                src.write_text(retention(16))
            elif case == "nested":
                src.write_text(nested())
            elif case == "fold":
                src.write_text((HERE / "fold.cl").read_text())
            else:
                src.write_text(lookup(case == "apart", mode == "split"))
            exe, env = compiler(directory, mode)
            args = [exe, "build", src, *FLAGS, "-o", dest]
            item["storage"] = storage(directory, src, mode, probe, expected, case == "tasks")
        commands[mode] = (dest, args, env)
        item["source"] = sha(src)
    rng = random.Random(seed)
    for phase, n in [("build", builds), ("run", runs)]:
        for i, pos, mode in schedule(modes, n, rng):
            dest, args, env = commands[mode]
            if phase == "build":
                dest.unlink(missing_ok=True)
                value = measure(args, env, b"", None)
                samples[mode]["binary_bytes"] = dest.stat().st_size
            else:
                value = measure([dest], ENV, INPUT, expected)
            if i:
                samples[mode][phase].append([*value, pos])
    for mode, item in samples.items():
        elapsed = statistics.median(x[0] for x in item["run"])
        rss = statistics.median(x[1] for x in item["run"]) / 2**20
        print(f"{case:7} {mode:13} {elapsed:8.3f} ms  {rss:6.2f} MiB", flush=True)
    return dict(stdout=expected.decode(), samples=samples)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_mutually_exclusive_group()
    actions.add_argument("--repeat", action="store_true", help="Repeat with a new order seed")
    actions.add_argument("--quick", action="store_true", help="Smoke test with two runs")
    actions.add_argument("--checks", action="store_true", help="Run the differential cases only")
    args = parser.parse_args()
    if not __debug__:
        raise SystemExit("Assertions must be enabled")
    OUT.mkdir(exist_ok=True, parents=True)
    name = "checks" if args.checks else ("smoke" if args.quick else "measurements")
    seed = 75229 if args.repeat else 14791
    if args.repeat:
        name = "repeat"
    report = dict(base=BASE, machine=platform.machine(), system=platform.system(),
                  release=platform.mac_ver()[0] or platform.release(),
                  rustc=command(["rustc", "-V"], text=True).stdout.strip(),
                  clang=command(["clang", "--version"], text=True).stdout.splitlines()[0],
                  patch=sha(HERE / "prototype.patch"))
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        directory = Path(tmp)
        probe = toolchains(directory)
        report["binaries"] = {mode: sha(directory / mode)
                              for mode in ("stock", "prototype", "libclust_runtime.a")}
        if args.checks:
            from checks import check_all
            report.update(check_all(directory, probe))
        else:
            if args.repeat:
                report["order_seed"] = seed
            report["cases"] = {}
            for case, expected in oracle().items():
                n = dict(fold=5, lookup=7, nested=3, apart=4, tasks=3)[case]
                builds = 1 if args.quick else ((11 + n) // n) * n
                runs = 2 if args.quick else ((23 + n) // n) * n
                report["cases"][case] = benchmark(directory, case, expected, probe, builds, runs, seed)
                (OUT / "partial.json").write_text(json.dumps(report, indent=2) + "\n")
        (OUT / (name + ".json")).write_text(json.dumps(report, indent=2) + "\n")
        print("Saved", name, flush=True)


if __name__ == "__main__":
    main()
