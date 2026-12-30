"""Instrument the emitted LLVM functions as well as their C harnesses."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
FIXTURES = ROOT / "cli/tests/fixtures/system"


def instrument(text, sanitizer):
    # Clang's sanitizer passes only visit LLVM functions with the matching
    # attribute. Keep the checked-in source and the compiler output intact.
    marked, count = re.subn(r"^(define [^\n]*) \{$", rf"\1 sanitize_{sanitizer} {{", text, flags=re.M)
    if not count or count != len(re.findall(r"^define ", text, re.M)):
        raise RuntimeError("could not instrument every emitted function")
    return marked


def check(directory, compiler, mode, fixture, sources, sanitizer):
    program = directory / "check.cl"
    program.write_text("\n".join(p.read_text() for p in [*sources, FIXTURES / f"{fixture}.cl"]))
    env = dict(os.environ, CLUST_SEMANTIC="a8.4", CLUST_PURO=mode)
    text = subprocess.check_output(
        [compiler, "emit-llvm", program, "--release"], text=True, env=env
    )
    marked = instrument(text, sanitizer)
    ir = directory / "check.ll"
    ir.write_text(marked)
    obj = directory / "check.o"
    exe = directory / "check"
    flags = ["clang", "-O1", "-fno-omit-frame-pointer", "-fno-sanitize-recover=all"]
    subprocess.run([*flags, "-Wno-override-module", f"-fsanitize={sanitizer}",
                    "-c", ir, "-o", obj], check=True)
    symbols = subprocess.check_output(["nm", "-u", obj], text=True)
    marker = "asan_report"
    if sanitizer == "thread":
        marker = "tsan_read" if fixture == "sync" else "tsan_atomic"
    if marker not in symbols:
        raise RuntimeError(f"no {marker} instrumentation in {fixture}")
    libs = []
    if fixture in ("callbacks", "thread_local", "sync"):
        libs.append(HERE / "posix.c")
    if fixture == "scheduler":
        libs += [env.get("CLUST_RUNTIME_LIB", compiler.with_name("libclust_runtime.a")), "-ldl", "-lm"]
        if os.uname().sysname == "Darwin":
            libs.append("-liconv")
    host = "address,undefined" if sanitizer == "address" else "thread"
    subprocess.run([*flags, f"-fsanitize={host}", "-std=c11", "-pthread", "-I", HERE, obj,
                    FIXTURES / f"{fixture}.c", *libs, "-o", exe], check=True)
    subprocess.run([exe], check=True, timeout=90, env=dict(env, TSAN_OPTIONS="halt_on_error=1"))
    print(f"{fixture} ({mode}, {host}) passed", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, default=ROOT / "target/release/clust")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="clust-sanitizers-") as work:
        sync_sources = ["posix.cl", "thread_local.cl", "sync.cl"]
        for mode in ("optimize", "off"):
            for fixture, files, sanitizer in [
                ("callbacks", ["request.cl", "resume.cl", "posix.cl"], "address"),
                ("scheduler", ["request.cl", "resume.cl"], "address"),
                ("atomic_threads", ["shared_word.cl"], "thread"),
                ("thread_local", ["thread_local.cl"], "thread"),
                ("sync", sync_sources, "thread"),
                ("sync", sync_sources, "address"),
            ]:
                check(Path(work), args.compiler.resolve(), mode, fixture,
                      [HERE / name for name in files], sanitizer)


if __name__ == "__main__":
    main()
