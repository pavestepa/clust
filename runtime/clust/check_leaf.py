"""Replay the SYS6 archive, ABI parity, failure and sanitizer checks."""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile

import build_leaf as leaf
from build_leaf import HERE, require
from check_sanitizers import FIXTURES, instrument

DARWIN = sys.platform == "darwin"
LIBS = ["-pthread", "-ldl", "-lm"] + (["-liconv"] if DARWIN else [])
CFLAGS = ["-std=c11", "-Wall", "-Wextra", "-Werror", "-pthread"]
HOST = b"4097 packets, 24000 commits, 24004 joins\n"
APP = b"Clust\n42\n"


def run(*cmd, **kwargs):
    subprocess.run(cmd, check=True, **kwargs)


def execute(exe, expected, status=0):
    result = subprocess.run([exe], capture_output=True, timeout=90,
                            env=dict(os.environ, TSAN_OPTIONS="halt_on_error=1"))
    diagnostic = result.stderr.endswith(b"Clust panic\n") if status == 101 else not result.stderr
    require(result.returncode == status and result.stdout == expected and diagnostic,
            f"{exe.name} returned {result.returncode}: {result.stdout!r} {result.stderr!r}")
    return result.stderr


def compare(work, obj, providers, expected, flags=(), status=0):
    exe = work / "linked"
    reports = []
    for provider in providers:
        leaf.check_providers([obj, provider], DARWIN)
        run("clang", *flags, obj, provider, *LIBS, "-o", exe)
        reports.append(execute(exe, expected, status))
    require(len(set(reports)) == 1, "provider diagnostics differ")


def reject(reason, func, *args):
    try:
        func(*args)
    except ValueError as error:
        require(reason in str(error), f"unexpected rejection: {error}")
        return
    raise ValueError(f"expected rejection: {reason}")


def negative_cases(work, archive, reference):
    reject("duplicate runtime providers", leaf.check_providers, [archive, reference], DARWIN)
    reject("runtime recursion", leaf.audit_ir,
           "define void @test() {\n  call void @clust_text_finish_v1()\n}")
    reject("recursive runtime calls", leaf.audit_ir,
           "define void @a() {\n  call void @b()\n}\ndefine void @b() {\n  call void @a()\n}")
    # Rebuild a member with one forbidden import and the same public ABI.
    bad = work / "bad.a"
    bad.write_bytes(archive.read_bytes())
    member = work / "leaf_platform.o"
    run("clang", *CFLAGS, "-Dabort=__rust_abort", "-c", HERE / "leaf_platform.c", "-o", member)
    run("ar", "rcs", bad, member)
    reject("__rust_abort", leaf.audit_archive, bad)


def checked_object(work, text, sanitizer):
    ir, obj = work / "instrumented.ll", work / "instrumented.o"
    ir.write_text(instrument(text, sanitizer))
    run("clang", "-O1", "-Wno-override-module", "-fno-omit-frame-pointer",
        f"-fsanitize={sanitizer}", "-c", ir, "-o", obj)
    imports = subprocess.check_output(["nm", "-u", obj], text=True)
    markers = ["asan_report"] if sanitizer == "address" else ["tsan_atomic", "tsan_read"]
    require(all(marker in imports for marker in markers), f"missing {sanitizer} instrumentation")
    return obj


def sanitizers(work, text, reference):
    for sanitizer in ("address", "thread"):
        kind = "address,undefined" if sanitizer == "address" else "thread"
        flags = ["-O1", "-fno-omit-frame-pointer", "-fno-sanitize-recover=all", f"-fsanitize={kind}"]
        host = work / "checked-host.o"
        run("clang", *CFLAGS, *flags, "-c", FIXTURES / "leaf.c", "-o", host)
        obj = checked_object(work, text, sanitizer)
        exe = work / "checked"
        adapters = [HERE / "leaf_platform.c", HERE / "leaf_commit.c"]
        run("clang", *CFLAGS, *flags, host, obj, *adapters, "-o", exe)
        execute(exe, HOST)
        if sanitizer == "address":
            # Use the same instrumented host with the prebuilt reference.
            # Only the Clust provider is instrumented internally.
            compare(work, host, [reference], HOST, flags)
            run("clang", *CFLAGS, *flags, work / "unwind.o", obj, *adapters, "-o", exe)
            execute(exe, b"drain\n", 101)
            hooked = text
            for name in ("malloc", "calloc", "free"):
                require(f"@{name}(" in text, f"missing allocation hook {name}")
                hooked = hooked.replace(f"@{name}(", f"@probe_{name}(")
            obj = checked_object(work, hooked, sanitizer)
            run("clang", *CFLAGS, *flags, FIXTURES / "leaf_faults.c", obj, *adapters, "-o", exe)
            execute(exe, b"")
        print(f"Passed {kind} checks", flush=True)


def check(work, compiler, reference, sanitize):
    host = work / "host.o"
    run("clang", *CFLAGS, "-O2", "-c", FIXTURES / "leaf.c", "-o", host)
    for coli_only in (False, True):
        mode = "COLI-only" if coli_only else "PURO"
        archive = work / "leaf.a"
        text = leaf.build(compiler, archive, coli_only)
        negative_cases(work, archive, reference)
        compare(work, host, [reference, archive], HOST)
        # Defer the choice of runtime until after object emission.
        obj = work / "app.o"
        flags = ["--coli-only"] if coli_only else []
        env = dict(os.environ, CLUST_RUNTIME_LIB=str(work / "absent.a"),
                   CLUST_PURO="optimize", CLUST_SEMANTIC="a8.4",
                   CLUST_CARGO="/missing/cargo", CLUST_RUSTC="/missing/rustc")
        run(compiler, "build", FIXTURES / "leaf.cl", "--release", "--emit=object",
            *flags, "-o", obj, env=env)
        imports = leaf.symbols(obj, DARWIN)[1] & leaf.ABI
        require(imports == leaf.ABI - {"clust_worker_packet_v1"},
                f"application did not exercise the expected symbols: {imports}")
        compare(work, obj, [reference, archive], APP)
        unwind = work / "unwind.o"
        run(compiler, "build", FIXTURES / "leaf_unwind.cl", "--release", "--emit=object",
            *flags, "-o", unwind, env=env)
        compare(work, unwind, [reference, archive], b"drain\n", status=101)
        exe = work / "app"
        run(compiler, "build", FIXTURES / "leaf.cl", "--release", *flags, "-o", exe,
            env=dict(env, CLUST_RUNTIME_LIB=str(archive)))
        execute(exe, APP)
        print(f"{mode}: archive checks, identical-object parity and CLI link passed", flush=True)
        if sanitize:
            sanitizers(work, text, reference)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, default=leaf.COMPILER)
    parser.add_argument("--reference", type=Path)
    parser.add_argument("--sanitizers", action="store_true")
    args = parser.parse_args()
    compiler = args.compiler.resolve()
    reference = args.reference or compiler.with_name("libclust_runtime.a")
    with tempfile.TemporaryDirectory(prefix="clust-leaf-") as directory:
        check(Path(directory), compiler, reference.resolve(), args.sanitizers)


if __name__ == "__main__":
    main()
