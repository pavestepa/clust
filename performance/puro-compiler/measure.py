"""C2 lexer comparison. Run after lab.py prepare and lexer-check on macOS."""
import os
import platform
import random
import shutil
import statistics
import struct
import subprocess
import tempfile
import time
from pathlib import Path

import lab

OUT = lab.OUT / "lexer-bench"
RESULT = lab.ROOT / "performance/results/2026-12-16/puro-compiler"
ROUNDS = 12
WORK = {
    "lexer": (lab.HERE / "clust/lexer.cl").read_bytes() * 12,
    "todo": (lab.REFERENCE / "performance/todo/clust/main.cl").read_bytes() * 12,
    "recovery": ("0x;next '\\u{d800}' @ λ /* nested /* x */ */\r\n".encode() * 1800),
}


def replace(s, pattern, replacement):
    assert s.count(pattern) == 1, pattern
    return s.replace(pattern, replacement)


def build():
    # Build temporary adapters with identical clocks around only the lexer.
    OUT.mkdir(exist_ok=True)
    source = OUT / "clust"
    shutil.copytree(lab.HERE / "clust", source, dirs_exist_ok=True)
    main = source / "main.cl"
    s = replace(main.read_text(), "    emit_source(source, source_only);", "")
    s = replace(s, "    var result = Lexed.new(id);", """    var before: u64 = 0;
    var after: u64 = 0;
    unsafe* { before = clock_gettime_nsec_np(4); }
    var result = Lexed.new(id);""")
    s = replace(s, "    result.run(sources[id].text);", """    result.run(sources[id].text);
    unsafe* { after = clock_gettime_nsec_np(4); }
    number((after - before) as usize);
    byte(80); byte(82); byte(48); byte(49);""")
    main.write_text('extern "C" fn clock_gettime_nsec_np(id: i32): u64;\n' + s)
    binaries = {}
    for mode in ("off", "optimize"):
        path = OUT / mode
        path.unlink(missing_ok=True)
        for action in ("emit-llvm", "build"):
            args = [lab.HOST, action, main, "--release", "--overflow-checks=on"]
            if action == "build":
                args.extend(["-o", path])
            run = lab.run(args, mode=mode)
            assert run.returncode == 0, run.stderr
            if action == "emit-llvm":
                (OUT / (mode + ".ll")).write_bytes(run.stdout)
        binaries[mode] = path

    oracle = OUT / "rust"
    shutil.copytree(lab.HERE / "oracle", oracle, dirs_exist_ok=True)
    manifest = oracle / "Cargo.toml"
    manifest.write_text(replace(manifest.read_text(), "../../../target/puro-compiler/reference",
                                str(lab.REFERENCE)))
    path = oracle / "src/main.rs"
    s = path.read_text()
    s = s[:s.index('    let mut out = b"PR01"')] + """
    extern "C" { fn clock_gettime_nsec_np(id: i32) -> u64; }
    let before = unsafe { clock_gettime_nsec_np(4) };
    let lexed = lex(SourceId(id), text);
    let elapsed = unsafe { clock_gettime_nsec_np(4) } - before;
    let mut out = elapsed.to_le_bytes().to_vec();
    out.extend_from_slice(b"PR01");
""" + s[s.index("    for token in lexed.tokens"):]
    path.write_text(s.replace("    let source = &sources[id];", ""))
    for name, checks in [("rust", "false"), ("checked", "true")]:
        target = OUT / (name + "-target")
        subprocess.run(["cargo", "build", "--release", "--offline", "--locked"], cwd=oracle,
                       env=dict(os.environ, CARGO_TARGET_DIR=str(target),
                                CARGO_PROFILE_RELEASE_OVERFLOW_CHECKS=checks), check=True)
        binaries[name] = target / "release" / lab.ORACLE.name
    return binaries


def sample(path, data):
    with tempfile.TemporaryFile() as inp, tempfile.TemporaryFile() as out:
        inp.write(data)
        inp.seek(0)
        start = time.monotonic_ns()
        with subprocess.Popen([path], stdin=inp, stdout=out, env=lab.env("optimize")) as proc:
            deadline = time.monotonic() + 60
            while True:
                pid, status, usage = os.wait4(proc.pid, os.WNOHANG)
                if pid:
                    break
                if time.monotonic() > deadline:
                    proc.kill()
                    raise TimeoutError(path)
                time.sleep(0.0002)
            proc.returncode = os.waitstatus_to_exitcode(status)
            assert proc.returncode == 0
        wall = time.monotonic_ns() - start
        out.seek(0)
        duration, = struct.unpack("<Q", out.read(8))
        payload = out.read()
        return dict(ns=duration, process_ns=wall, rss_bytes=usage.ru_maxrss,
                    output=lab.digest(payload)), payload


def interval(values):
    rng = random.Random(1602)
    draws = sorted(statistics.median(rng.choices(values, k=len(values))) for _ in range(5000))
    return [statistics.median(values), draws[124], draws[4874]]


def main():
    assert platform.system() == "Darwin"
    binaries = build()
    report = dict(platform=platform.platform(), host=lab.sha(lab.HOST), rounds=ROUNDS,
                  cpu=platform.machine(),
                  rustc=subprocess.check_output(["rustc", "-Vv"], text=True).strip(),
                  clang=subprocess.check_output(["clang", "--version"], text=True).strip(),
                  binaries={k: dict(size=v.stat().st_size, sha256=lab.sha(v)) for k,v in binaries.items()},
                  workloads={})
    RESULT.mkdir(exist_ok=True, parents=True)
    for name, text in WORK.items():
        data = lab.request(0, b"bench.cl", text)
        warm = [sample(path, data)[1] for path in binaries.values()]
        assert all(w == warm[0] for w in warm)
        records = lab.records(warm[0])
        assert records and records[-1][0] in (2, 3)
        samples = []
        order = list(binaries)
        for i in range(ROUNDS):
            run = {}
            for key in order:
                row, payload = sample(binaries[key], data)
                assert payload == warm[0]
                run[key] = row
            samples.append(run)
            order = order[1:] + order[:1]
        entry = dict(bytes=len(text), sha256=lab.digest(text), samples=samples, records=len(records),
                     medians={}, paired={})
        for key in binaries:
            entry["medians"][key] = {m: statistics.median(r[key][m] for r in samples)
                                      for m in ("ns", "rss_bytes", "process_ns")}
            entry["paired"][key] = {m: interval([r["optimize"][m]/r[key][m] for r in samples])
                                    for m in ("ns", "rss_bytes")}
        report["workloads"][name] = entry
        print(name, entry["medians"], flush=True)
        lab.save_json(RESULT / "lexer.json", report)


if __name__ == "__main__":
    main()
