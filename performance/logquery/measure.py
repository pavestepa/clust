"""Paired native benchmarks. Run from any directory with Python 3.9+ on Unix."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import random
import shutil
import statistics
import subprocess as sp
import sys
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "target/logquery"
CLUST = ROOT / "target/release/clust"
OLD_REVISION = "7307abd87e08857638e10fc6d1241793ffbb3c10"
PREVIOUS = OUT / "previous"
MODES = ["off", "previous", "optimize", "rust"]
RG = ["rg", "--no-config", "--color=never", "-a", "-F", "-c", "ERROR", "-"]
ENV = dict(os.environ, CLUST_RUSTC="/missing", CLUST_CARGO="/missing")
for key in ["CLUST_PURO_EXPLAIN", "CLUST_EXCLUSIVITY", "CLUST_COMPILER_TIMINGS", "CLUST_CLANG"]:
    ENV.pop(key, None)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def measure(command, env, source, output):
    with open(source, "rb") as stdin, open(output, "wb") as stdout:
        start = time.perf_counter_ns()
        process = sp.Popen(command, env=env, stdin=stdin, stdout=stdout)
        _, status, usage = os.wait4(process.pid, 0)
        elapsed = (time.perf_counter_ns() - start) / 1e6
        process.returncode = os.waitstatus_to_exitcode(status)
        if process.returncode:
            raise sp.CalledProcessError(process.returncode, command)
    return [round(elapsed, 3), usage.ru_maxrss * (1 if sys.platform == "darwin" else 1024)]


def corpus(path, records):
    rng = random.Random(14791)
    with path.open("wb") as f:
        for i in range(records):
            service = ["api", "web", "job"][rng.randrange(3)]
            status = rng.choice([200, 200, 201, 304, 400, 404, 500, 503])
            ms = rng.choice([0, 49, 50, 199, 200, 999, 1000, rng.randrange(100000)])
            size = rng.randrange(100000000)
            tag = "ERROR" if i % 11 == 0 else "ok"
            text = f"{tag} request={i:010d} route=/v2/logs/" + "x" * rng.randrange(51)
            row = f"{service}\t{status}\t{ms}\t{size}\t{text}".encode()
            if i % 29 == 0:
                row = b"bad\trow\tERROR\tERROR"
            if i % 97 == 0:
                row = b"web\t500\t9999999\t123\tx\0\xff"
            if i % 1543 == 0:
                row += b"\r"
            f.write(row + (b"\n" if i + 1 < records else b""))


def reference(data, search):
    counters = [0] * 28
    rows = data.split(b"\n")
    if not rows[-1]:
        rows.pop()
    if search:
        return ("%d\n" % sum(b"ERROR" in row for row in rows)).encode()
    for row in rows:
        try:
            label, status, ms, size, _ = row.split(b"\t", 4)
            base = 1 + 8 * [b"api", b"web", b"job"].index(label)
            if len(status) != 3 or not all(v.isdigit() for v in [status, ms, size]):
                raise ValueError
            code, latency, amount = (int(s.lstrip(b"0") or b"0") for s in [status, ms, size])
            if not (100 <= code <= 599 and latency <= 999999 and amount <= 99999999):
                raise ValueError
        except ValueError:
            counters[0] += 1
            continue
        counters[base] += 1
        counters[base+1] += amount
        counters[base+2] += latency
        counters[base+3] += int(code >= 500)
        counters[base+4+sum(latency >= t for t in (50, 200, 1000))] += 1
        if code >= 500 or latency >= 1000:
            counters[25] += 1
            counters[26] += latency
            counters[27] ^= latency
    return "".join(f"{n}\n" for n in counters).encode()


def stress():
    rng = random.Random(173)
    texts = [b"", b"\n", b"ERR\nOR\n", b"ERROR\0\xffERROR", b"\r\n\n",
             b"api\t100\t0\t0\t", b"web\t599\t999999\t99999999\tERROR\r\n"]
    for delta in [-2, -1, 0, 1, 2, 262150]:
        texts.append(b"job\t500\t1000\t1\t" + b"x" * (262144 + delta - 15) +
                     b"ERROR\ninvalid\napi\t200\t3\t4\tlast")
    malformed = [b"0", b"00000000009", b"99999999", b"", b"9z", b"3_3", b"999999",
                 b"-1", b"\0", b"\xff", b"1000000", b"100000000", b"1" * 100]
    texts.append(b"\n".join(b"api\t404\t" + rng.choice(malformed) + b"\t" +
                            rng.choice(malformed) + b"\t" + rng.randbytes(8) for _ in range(2000)))
    return texts


def build(case, builds, report):
    checks = "on" if case in ("checked", "gather") else "off"
    source = case if case in ("signal", "gather") else "main"
    cl = OUT / (case + ".cl")
    text = (HERE / (source + ".cl")).read_text()
    if case == "search":
        text = text.replace("return false;", "return true;", 1)
    cl.write_text(text)
    rs = OUT / (case + ".rs")
    rs.write_text((HERE / (source + ".rs")).read_text())
    commands = {}
    for mode in MODES:
        output = OUT / f"{case}-{mode}"
        compiler = PREVIOUS / "target/release/clust" if mode == "previous" else CLUST
        env = dict(ENV, CLUST_PURO="optimize" if mode == "previous" else mode)
        variant = report[mode] = dict(build=[], edit=[], run=[])
        if mode == "rust":
            cmd = ["rustc", "--edition=2021", "-C", "opt-level=3", "-C", f"overflow-checks={checks}",
                   rs, "-o", output]
            if case == "search":
                cmd += ["--cfg", "search"]
        else:
            args = [cl, "--release", f"--overflow-checks={checks}"]
            cmd = [compiler, "build", *args, "-o", output]
            ir = sp.run([compiler, "emit-llvm", *args], env=dict(env, CLUST_PURO_EXPLAIN="1"),
                        capture_output=True, check=True, text=True)
            assert "fallback" not in ir.stderr and "rejected physical" not in ir.stderr
            if mode == "off":
                analyzed = sp.check_output([compiler, "emit-llvm", *args],
                                           env=dict(env, CLUST_PURO="analyze"), text=True)
                assert analyzed == ir.stdout
            if mode == "optimize":
                if case == "gather":
                    assert "single field vector" in ir.stderr and ".column1(" in ir.stdout
                else:
                    assert "streaming reduction" in ir.stderr
                if case not in ("signal", "gather"):
                    assert "call ptr @memchr" in ir.stdout and "%puro.view" in ir.stdout
            variant["plans"] = [s for s in ir.stderr.splitlines() if "benefit=" in s or "verified byte" in s]
            ll = output.with_suffix(".ll")
            ll.write_text(ir.stdout)
            optimized = sp.check_output(["clang", "-O3", "-Wno-override-module", "-S", "-emit-llvm",
                                         ll, "-o", "-"], text=True)
            output.with_suffix(".optimized.ll").write_text(optimized)
            variant["optimized_realloc_sites"] = sum("@realloc(" in line and "call " in line for line in optimized.splitlines())
            if case == "signal" and mode == "optimize":
                assert "@realloc(" not in optimized
            # This probe is restricted to these vector-only programs.
            assert "@malloc(" not in ir.stdout and "@calloc(" not in ir.stdout
            instrumented = output.with_suffix(".probe.ll")
            instrumented.write_text(ir.stdout.replace("@realloc(", "@probe_realloc(")
                                    .replace("@free(", "@probe_free("))
            sp.run(["clang", "-O3", "-Wno-override-module", instrumented, HERE / "probe.c",
                    "-o", output.with_suffix(".probe")], check=True)
        commands[mode] = (cmd, env, output)
    original = {cl: cl.read_text(), rs: rs.read_text()}
    edits = {"gather": ("1013904223", "1013904225"), "signal": ("23", "25"), "search": ("ERROR", "WARN!"), "analytics": ("599", "598")}
    before, after = edits["analytics" if case == "checked" else case]
    for i in range(builds+1):
        for mode in rotate(MODES, i):
            cmd, env, output = commands[mode]
            if output.exists():
                output.unlink()
            path = rs if mode == "rust" else cl
            edited = original[path].replace(before, after)
            assert edited != original[path]
            path.write_text(original[path])
            clean = measure(cmd, env, os.devnull, OUT / "compiler.txt")
            report[mode]["file_bytes"] = output.stat().st_size
            path.write_text(edited)
            edit = measure(cmd, env, os.devnull, OUT / "compiler.txt")
            if i:
                report[mode]["build"].append(clean)
                report[mode]["edit"].append(edit)
    # All timed executions use the original input program.
    for path, body in original.items():
        path.write_text(body)
    for cmd, env, _ in commands.values():
        sp.run(cmd, check=True, env=env, stdout=sp.DEVNULL)
    return {mode: [cmd[2]] for mode, cmd in commands.items()}


def rotate(names, index):
    shift = index % len(names)
    return names[shift:] + names[:shift]


def reference_signal():
    mask = (1 << 64) - 1
    seed, count, bits, trace = 37, 0, 7, 0
    total = 13
    for i in range(8000000):
        seed = (6364136223846793005 * seed + 1) & mask
        if seed % 7 < 4:
            total += seed ** 2 + 23
            bits ^= seed
            count += 1
        if i % 1000000 == 0:
            trace += total
    return f"{trace & mask}\n{count}\n{total & mask}\n{bits}\n".encode()


def run_case(case, args, data, report):
    commands = build(case, args.builds, report)
    if case == "gather":
        data = Path(os.devnull)
        index, total = 857, 0
        for _ in range(8000000):
            index = (index * 1664525 + 1013904223) % 1048576
            total += index * index + 17
        expected = f"{total}\n".encode()
    elif case == "signal":
        data = Path(os.devnull)
        expected = reference_signal()
    else:
        expected = reference(data.read_bytes(), case == "search")
        for sample in stress():
            answer = reference(sample, case == "search")
            for mode, command in commands.items():
                actual = sp.check_output(command, input=sample, timeout=30)
                assert actual == answer, (case, mode, len(sample), answer, actual)
        if case == "search":
            commands["ripgrep"] = RG
            report["ripgrep"] = dict(run=[])
    for mode in ["off", "previous", "optimize"]:
        with data.open("rb") as stdin:
            result = sp.run([commands[mode][0].with_suffix(".probe")], stdin=stdin, capture_output=True, check=True)
        assert result.stdout == expected
        counts = list(map(int, result.stderr.split()))
        assert len(counts) == 4 and counts[3] == 0, counts
        report[mode]["vectors"] = counts
    if case == "gather":
        assert report["off"]["vectors"][2] == 2 * report["optimize"]["vectors"][2]
    if case == "signal":
        assert report["optimize"]["vectors"] == [0] * 4
    for i in range(args.runs + 1):
        for mode in rotate(list(commands), i):
            output = OUT / "stdout.txt"
            row = measure(commands[mode], ENV, data, output)
            assert output.read_bytes() == expected, (case, mode)
            if i:
                report[mode]["run"].append(row)
    for mode in commands:
        r = report[mode]
        r["stdout"] = expected.decode().splitlines()
        for key in ["build", "edit", "run"]:
            if key not in r:
                continue
            times, rss = zip(*r[key])
            med = statistics.median(times)
            r[key+"_median_ms"] = round(med, 4)
            r[key+"_mad_ms"] = round(statistics.median(abs(t-med) for t in times), 4)
            r[key+"_median_rss"] = int(statistics.median(rss))
        print(case, mode, r["run_median_ms"], r["run_median_rss"], r.get("build_median_ms"),
              r.get("vectors"), flush=True)


def retention():
    snapshots = []
    for second in [False, True]:
        source = OUT / "retention.cl"
        body = (HERE / "retention.cl").read_text()
        if second:
            body = body.replace("// SECOND_USE", "assert(original.len() == bytes);")
        source.write_text(body)
        for mode in ["off", "optimize"]:
            proc = sp.run([CLUST, "emit-llvm", source, "--release"], check=True,
                          env=dict(ENV, CLUST_PURO=mode, CLUST_PURO_EXPLAIN="1"),
                          capture_output=True, text=True)
            released = mode == "optimize" and not second
            assert ("release copied source" in proc.stderr) == released
            assert "fallback" not in proc.stderr and "rejected physical" not in proc.stderr
            assert "@malloc(" not in proc.stdout and "@calloc(" not in proc.stdout
            ll = OUT / "retention.ll"
            ll.write_text(proc.stdout.replace("@realloc(", "@probe_realloc(")
                          .replace("@free(", "@probe_free("))
            binary = OUT / "retention"
            sp.run(["clang", "-O3", "-Wno-override-module", ll, HERE / "probe.c",
                    CLUST.with_name("libclust_runtime.a"), "-lpthread", "-ldl", "-lm",
                    *(["-liconv"] if sys.platform == "darwin" else []), "-o", binary], check=True)
            for i in range(12):
                result = sp.run([binary], input=bytes([i]), capture_output=True, check=True, timeout=30)
                before, after, requests, total, peak, rest = map(int, result.stderr.split())
                size = [4096, 1048576, 16777216][i % 3]
                field = [20, 1024][i % 2]
                capacity = [32, 1024][i % 2]
                assert peak == size + capacity and rest == 0
                assert before == after == (capacity if released else peak)
                snapshots.append(dict(source=size, field=field, second_read=second, mode=mode,
                                      wait="sleep" if i >= 6 else "yield", before=before, after=after,
                                      requests=requests, requested_bytes=total, peak=peak, final=rest))
    return snapshots


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--records", type=int, default=400000)
    parser.add_argument("--builds", type=int, default=12)
    parser.add_argument("--runs", type=int, default=20)
    args = parser.parse_args()
    if not __debug__ or min(args.builds, args.runs) < 1 or args.records < 20:
        raise ValueError("use assertions, positive sample counts and at least 20 records")
    if not shutil.which("rg"):
        raise RuntimeError("ripgrep is required for the fixed-string control")
    OUT.mkdir(exist_ok=True, parents=True)
    sp.run(["cargo", "build", "--release", "--locked", "--offline", "-p", "clust", "-p", "clust-runtime"],
           cwd=ROOT, check=True)
    PREVIOUS.mkdir(exist_ok=True)
    archive = sp.check_output(["git", "archive", OLD_REVISION, "Cargo.toml", "Cargo.lock", "compiler",
                               "cli", "runtime", "stdlib", "lsp/Cargo.toml", "lsp/src"], cwd=ROOT)
    sp.run(["tar", "-xf", "-"], cwd=PREVIOUS, input=archive, check=True)
    sp.run(["cargo", "build", "--release", "--locked", "--offline", "-p", "clust", "-p", "clust-runtime"],
           cwd=PREVIOUS, check=True)
    data = OUT / "events.tsv"
    corpus(data, args.records)
    sources = [*HERE.glob("*.cl"), *HERE.glob("*.rs"), HERE / "measure.py", HERE / "probe.c",
               *(ROOT / "compiler/src").rglob("*.cl"), ROOT / "compiler/io.c", ROOT / "compiler/bundle.py",
               *(p for p in (ROOT / "compiler/bootstrap").rglob("*") if p.suffix in {".rs", ".py", ".h", ".c"}),
               ROOT / "cli/src/main.rs", ROOT / "cli/src/selection.rs",
               *(ROOT / "compiler/rust/core/src/puro").rglob("*.rs"), ROOT / "compiler/rust/core/src/puro.rs",
               ROOT / "compiler/rust/core/src/llvm.rs", ROOT / "compiler/rust/core/src/llvm/bytes.rs", ROOT / "compiler/rust/core/src/llvm/vector.rs",
               ROOT / "compiler/rust/core/src/llvm/operations.rs",
               ROOT / "compiler/rust/core/src/mir/returns/view_inference.rs", ROOT / "compiler/rust/core/src/rust/continuation.rs"]
    cpu = platform.machine()
    if sys.platform == "darwin":
        info = sp.run(["sysctl", "-n", "machdep.cpu.brand_string"], text=True, capture_output=True)
        if info.returncode == 0:
            cpu = info.stdout.strip()
    report = dict(cpu=cpu, python=platform.python_version(), previous=OLD_REVISION, base=sp.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
                  source_sha256={str(p.relative_to(ROOT)): digest(p) for p in sorted(sources)},
                  host=platform.platform(), tools={tool:sp.check_output([tool,"--version"],text=True).splitlines()[0]
                                                   for tool in ["rustc", "clang", "rg"]},
                  arguments=vars(args), input_bytes=data.stat().st_size, input_sha256=digest(data),
                  stress_cases=len(stress()), cases={})
    report["retention"] = retention()
    for case in ["checked", "analytics", "search", "signal", "gather"]:
        report["cases"][case] = {}
        run_case(case, args, data, report["cases"][case])
        (OUT / "samples.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
