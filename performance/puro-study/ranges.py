"""Matched-input controls for range analysis. Run with Python 3.9+ from the repo."""
import json
import platform
import random
import re
import shutil
import subprocess as sp
import tempfile
from pathlib import Path
from statistics import median

import study
from study import BASE, ENV, FLAGS, HERE, INPUT, OUT, ROOT, command, measure, schedule, sha
from summarize import paired

RESULT = ROOT / "target/puro-fold"
CURRENT = ROOT / "target/release/clust"
RUST = ["rustc", "--edition=2021", "-Copt-level=3", "-Coverflow-checks=yes",
        "-Ccodegen-units=1"]

# Both tests depend on an external input. The first is a different reduction
# with a small modulus. The second has no array, push, observer or addition fold.
RESIDUES = """extern "C" fn getchar():i32;
fn aggregate(data:Array<u32>):u32 {
    var total:u32=17;
    var j:usize=0;
    while j<data.len() {total+=data.at(j);j+=1;}
    return total;
}
fn main():i32 {
    var offset:u32=0;
    unsafe* {offset=getchar() as u32;}
    var values:Array<u32>=[];
    var i:u32=0;
    while i<4194304 {
        values.push((i+offset)%251);
        i+=1;
    }
    println(aggregate(values));
    return 0;
}"""
RESIDUE_RS = """fn main() {
    let offset = seed() as u32;
    let mut total = 17u32;
    for i in 0..4194304u32 { total += (i+offset)%251; }
    println!("{total}");
}"""
DIGEST = """extern "C" fn getchar():i32;
fn main():i32 {
    var state:u64=0;
    unsafe* {state=getchar() as u64;}
    var digest:u64=77;
    var i:u64=0;
    while i<8388608 {
        state=(state*131+i)&65535;
        digest=digest^state;
        i+=1;
    }
    println(digest);
    return 0;
}"""
DIGEST_RS = """fn main() {
    let mut x = seed();
    let mut digest = 77u64;
    for i in 0..8388608u64 { x=(x*131+i)&65535; digest ^= x; }
    println!("{digest}");
}"""
LIBC = """extern "C" {fn getchar() -> i32;}
fn seed() -> u64 { unsafe {getchar() as u64} }
"""


def oracle(name, n, seed):
    if name == "residues":
        return 17 + sum((i + seed) % 251 for i in range(4194304))
    if name == "digest":
        result = 77
        for i in range(8388608):
            seed = (seed * 131 + i) & 65535
            result ^= seed
        return result
    result = 19
    for _ in range(n):
        seed = (seed * 1664525 + 1013904223) & 4294967295
        result += seed
    return result


def variants(name, n):
    src = (HERE / "fold.cl").read_text().replace("1048576", str(n))
    rust = (HERE / "reference.rs").read_text().replace("1_048_576", str(n))
    if name in ("residues", "digest"):
        src, ctrl = (RESIDUES, RESIDUE_RS) if name == "residues" else (DIGEST, DIGEST_RS)
        return dict(previous=("prototype", src), current=("current", src),
                    rust_std=("rust", rust[:rust.index("fn step(")] + ctrl),
                    rust_libc=("rust", LIBC + ctrl))
    matched = LIBC + rust[rust.index("fn step("):]
    modes = dict(previous=("prototype", src), current=("current", src),
                 rust_std=("rust", rust), rust_libc=("rust", matched))
    if name == "fold":
        # The byte cast changes EOF behavior. Use it only as a control on valid bytes.
        bounded = src.replace("getchar() as u64", "(getchar() as u8) as u64")
        direct = src[:src.index("fn sum")] + src[src.index("fn main"):]
        direct = direct.replace("var rows: Array<(u64,u64,u64,u64)> = [];", "var total:u64=19;")
        direct = direct.replace("rows.push((x,seed,seed ^ x,x * 3));", "total+=seed;")
        direct = direct.replace("report(rows)", "total")
        modes.update(stock=("stock", src), old_byte=("prototype", bounded),
                     old_direct=("prototype", direct), new_direct=("current", direct))
    return modes


def prepare(d):
    command(["cargo", "build", "--release", "--locked", "-p", "clust", "-p",
             "clust-runtime"], cwd=ROOT, env=dict(ENV,CARGO_TARGET_DIR=str(ROOT / "target")))
    archived = ROOT / "performance/results/2026-12-16/puro-study/measurements.json"
    hashes = json.loads(archived.read_text())["binaries"]
    if all((OUT / k).exists() and sha(OUT / k) == v for k, v in hashes.items()):
        for k in hashes:
            shutil.copy2(OUT / k, d / k)
    else:
        study.toolchains(d)
    shutil.copy2(CURRENT, d / "current")
    return {k: sha(d / k) for k in ("stock", "prototype", "current")}


def inspect(d, name, key, cli, src, env, sample):
    r = command([cli, "emit-llvm", src, *FLAGS], text=True,
                env=dict(env, CLUST_PURO_EXPLAIN="1"))
    assert not any(reason in r.stderr for reason in
                   ("rejected physical", "emission fallback", "panicked at"))
    markers = ("streaming reduction", "proven checked prefix", "deferred checked addition",
               "peeled narrowing loop entry", "checked loop unroll hint")
    sample["decisions"] = [s for s in r.stderr.splitlines() if s.startswith("PURO ")
                           and any(k in s for k in markers)]
    sample["vector"] = "call ptr @realloc" in r.stdout
    if name == "fold" and key in ("current", "previous"):
        command(["clang", "-S", "-O3", "-Wno-override-module", "-x", "ir", "-", "-o",
                 RESULT / (key + ".s")], input=r.stdout.encode())
    if key != "current":
        return None
    if name != "digest":
        assert "proven checked prefix" in r.stderr and not sample["vector"]
    if name != "residues":
        assert "peeled narrowing loop entry" in r.stderr
    if name in ("digest", "residues") and platform.machine() in ("arm64", "aarch64"):
        # An execution-only control. Remove just the LLVM loop attachment.
        # Leave instructions, branches and even the unused metadata intact.
        ir, count = re.subn(r", !llvm\.loop ![0-9]+", "", r.stdout)
        assert count == 1 and "checked loop unroll hint" in r.stderr
        dest = d / "program_no_hint"
        study.compile_ir(d, ir).replace(dest)
        return dest
    return None


def compile_cases(d, name, n):
    modes = variants(name, n)
    programs, samples, builds = {}, {}, {}
    for key, (kind, body) in modes.items():
        dest = d / ("program_" + key)
        rust = kind == "rust"
        src = d / (key + ".rs" if rust else "source.cl")
        src.write_text(body)
        sample = samples[key] = dict(source=sha(src), build=[], run=[[], []])
        if rust:
            flags = ["--cfg", "fold", "--cfg", "compact"] if name in ("fold", "long") else []
            args, env = [*RUST, *flags, src, "-o", dest], ENV
            if name == "fold":
                command([*RUST, *flags, src, "--emit=asm", "-o", RESULT / (key + ".s")], env=ENV)
        else:
            _, env = study.compiler(d, "stock")
            cli = d / kind
            args = [cli, "build", src, *FLAGS, "-o", dest]
            control = inspect(d, name, key, cli, src, env, sample)
            if control:
                programs["no_hint"] = control
                samples["no_hint"] = dict(source=sha(src), run=[[], []])
        programs[key] = dest
        builds[key] = (args, env, src, body)
    assert samples["previous"]["source"] == samples["current"]["source"]
    for i, pos, key in schedule(list(modes), 10, random.Random(217)):
        args, env, src, body = builds[key]
        src.write_text(body)
        programs[key].unlink(missing_ok=True)
        value = measure(args, env, b"", None)
        if i:
            samples[key]["build"].append([*value, pos])
    for key, dest in programs.items():
        samples[key]["bytes"] = dest.stat().st_size
    return samples, programs


def check_inputs(programs):
    for byte in range(256):
        outputs = [command([programs[label]], input=bytes([byte]), env=ENV).stdout
                   for label in ("current", "previous", "rust_libc", "rust_std")]
        assert len(set(outputs)) == 1
    failures = []
    for key in ("current", "previous", "stock"):
        p = sp.run([programs[key]], input=b"", capture_output=True, timeout=10, env=ENV)
        failures.append((p.returncode, p.stdout, p.stderr))
    assert len(set(failures)) == 1 and failures[0][0] == 101


def benchmark(d, name, n):
    expected = f"{oracle(name, n, INPUT[0])}\n".encode()
    samples, programs = compile_cases(d, name, n)
    for k, seed in enumerate((17041, 60271)):
        for i, pos, label in schedule(list(samples), 36, random.Random(seed)):
            value = measure([programs[label]], ENV, INPUT, expected)
            if i:
                samples[label]["run"][k].append([*value, pos])
    if name == "fold":
        check_inputs(programs)
    for key, sample in samples.items():
        times = [round(median(x[0] for x in series), 3) for series in sample["run"]]
        rss = [round(median(x[1] for x in series) / 2**20, 2) for series in sample["run"]]
        ratios = [[round(x, 3) for x in paired(a, b)]
                  for a, b in zip(sample["run"], samples["current"]["run"])]
        print(name, key, times, rss, ratios, flush=True)
    return dict(output=expected.decode(), samples=samples)


def main():
    if not __debug__:
        raise SystemExit("Assertions must be enabled")
    RESULT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=RESULT) as tmp:
        d = Path(tmp)
        report = dict(base=BASE, binaries=prepare(d), machine=platform.machine(),
                      system=platform.system(), release=platform.mac_ver()[0] or platform.release(),
                      rust=command(["rustc", "-V"], text=True).stdout.strip(),
                      clang=command(["clang", "--version"], text=True).stdout.splitlines()[0],
                      cases={})
        for name, n in (("fold", 1048576), ("long", 16777216), ("residues", 4194304),
                        ("digest", 8388608)):
            report["cases"][name] = benchmark(d, name, n)
            (RESULT / "timings.json").write_text(json.dumps(report, indent=2) + "\n")
        report.update(seeds=256, empty_input_exit=101)
        (RESULT / "timings.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
