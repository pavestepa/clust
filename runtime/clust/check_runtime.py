"""Differential replay for native objects plus standalone Clust I/O and service tests."""
import argparse
import os
from pathlib import Path
import resource
import socket
import subprocess as sp
import tempfile

import build_leaf as leaf
import build_runtime as runtime
from build_leaf import HERE, ROOT, require
from check_leaf import CFLAGS, LIBS, DARWIN, run, reject
from check_sanitizers import instrument

TESTS = HERE / "tests"
BACKENDS = ("poll", "kqueue" if DARWIN else "epoll")
if not DARWIN and os.getenv("CLUST_TEST_URING") == "1":
    BACKENDS += ("uring",)


def execute(exe, backend=None, *args, cwd=None):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CLUST_")}
    env.update(CLUST_WORKERS="4", TSAN_OPTIONS="halt_on_error=1")
    if backend:
        env.update(CLUST_IO_BACKEND=backend, CLUST_IO_DIAGNOSTICS="1")
    proc = sp.run([exe, *args], env=env, cwd=cwd, capture_output=True, timeout=30)
    if backend:
        expected = f"Clust I/O backend: {backend.capitalize()}\n".encode()
        require(expected in proc.stderr, f"wrong driver: {proc.stderr!r}")
    return proc.returncode, proc.stdout, proc.stderr


def host(work, name, objects, flags=()):
    exe = work / name
    run("clang", *CFLAGS, "-I", HERE, "-O2", *flags, TESTS / (name + ".c"),
        *objects, *LIBS, "-o", exe)
    for backend in (("uring",) if name == "ring_model" else BACKENDS):
        rc, output, error = execute(exe, backend)
        require(rc == 0 and b"passed" in output, f"{name}, {backend}: {rc}, {output!r}, {error!r}")


def checked(work, modules, kind):
    objects = []
    for name, text in modules.items():
        path = work / (name + ".ll")
        path.write_text(instrument(text, kind))
        obj = path.with_suffix(".o")
        run("clang", "-O1", "-Wno-override-module", "-fno-omit-frame-pointer",
            f"-fsanitize={kind}", "-c", path, "-o", obj)
        imports = sp.check_output(["nm", "-u", obj], text=True)
        marker = "asan_report" if kind == "address" else "tsan_read"
        require(marker in imports, f"{name} missing {kind} instrumentation")
        objects.append(obj)
    flags = ["-O1", "-fno-omit-frame-pointer", "-fno-sanitize-recover=all",
             "-fsanitize=address,undefined" if kind == "address" else "-fsanitize=thread"]
    flags.extend(runtime.openssl_includes())
    objects.extend(HERE / (name[:-2] + ".c") for name in runtime.MEMBERS
                   if name[:-2] not in modules)
    for name in ("native", "stress"):
        host(work, name, objects, flags)
    host(work, "ring_model", [obj for obj in objects if obj.name != "ring.c"], flags)
    print(f"Passed {kind} on both drivers", flush=True)


def native_library(work, compiler, archive, flags):
    # Produce real standard-library applications without either Rust tool.
    env = dict(os.environ, CLUST_RUNTIME_LIB=str(archive), CLUST_RUNTIME="clust",
               CLUST_CARGO="/missing/cargo", CLUST_RUSTC="/missing/rustc")
    (work / "sample.txt").write_bytes(b"Clust\n")
    grep = work / "grep"
    run(compiler, "build", ROOT / "examples/grep/main.cl", "--release", *flags,
        "-o", grep, env=env)
    require(execute(grep, None, "lust", work / "sample.txt") == (0, b"Clust\n", b""),
            "standard streams or argument initialization failed")
    for name in ("file_read", "file_write", "file_ranges", "tcp_echo"):
        src = TESTS / "file_ranges.cl" if name == "file_ranges" else ROOT / "examples" / name / "main.cl"
        exe = work / name
        # Avoid scalarizing large nested 4096-byte tuples in the two
        # largest fixtures. The runtime archive is optimized in both modes.
        if name in ("tcp_echo", "file_ranges"):
            obj = work / (name + ".o")
            ir = sp.check_output([compiler, "emit-llvm", src, "--release", *flags], env=env)
            run("clang", "-Wno-override-module", "-O0", "-x", "ir", "-c", "-", "-o", obj, input=ir)
            run("clang", obj, archive, *LIBS, "-o", exe)
        else:
            run(compiler, "build", src, "--release", *flags, "-o", exe, env=env)
        if name == "tcp_echo":
            setup = work / "setup.o"
            run("clang", *CFLAGS, "-Dclust_tcp_socket=real_tcp_socket",
                "-Dclust_transfer=real_transfer", "-c", HERE / "platform.c", "-o", setup)
            pair = work / "echo_pair"
            run("clang", *CFLAGS, obj, setup, TESTS / "echo_pair.c", archive, *LIBS, "-o", pair)
            for backend in BACKENDS:
                if backend != "uring":
                    rc, out, err = execute(pair, backend)
                    require(rc == 0, f"socket pair echo, {backend}: {rc}, {out!r}, {err!r}")
            try:
                with socket.socket() as sock:
                    sock.bind(("127.0.0.1", 0))
            except PermissionError:
                print("TCP echo linked, skipped execution because loopback bind is denied", flush=True)
                continue
        for backend in BACKENDS:
            out = work / ("ranges.txt" if name == "file_ranges" else "output.txt")
            out.unlink(missing_ok=True)
            result = sp.run([exe], cwd=work, env=dict(env, CLUST_IO_BACKEND=backend),
                            capture_output=True, timeout=30)
            require(result.returncode == 0, f"{name}, {backend}: {result.returncode} {result.stderr!r}")
            if name in ("file_write", "file_ranges"):
                want = b"Clust\n" if name == "file_write" else b"\0usClust"
                require(out.read_bytes() == want, f"{name}, {backend}: unexpected file contents")
    print("Native I/O library checks passed", flush=True)


def check(work, compiler, reference, sanitize):
    archive = work / "clust.a"
    host(work, "stress", [reference])
    for coli in (False, True):
        modules = runtime.build(compiler, archive, coli)
        reject("duplicate runtime providers", leaf.check_providers, [archive, reference],
               DARWIN, runtime.ABI)
        for name in ("stress", "native", "ring_model"):
            host(work, name, [archive])
        for path, code, output in (
            (ROOT / "examples/clust_continuations_resources/main.cl", 0, b"40\n1\n1\n"),
            (ROOT / "cli/tests/fixtures/stdlib/channels.cl", 0, b"2\n3\n1\n4\n5\n7\n6\n8\n9\n"),
            (ROOT / "cli/tests/fixtures/stdlib/tasks.cl", 0, b"1\n10\n2\n20\n3\n30\n4\n40\n"),
            (ROOT / "cli/tests/fixtures/stdlib/group_cleanup.cl", 0, b"2\n3\n1\n4\n5\n"),
            (ROOT / "cli/tests/fixtures/stdlib/documents.cl", 0, b""),
            (ROOT / "cli/tests/fixtures/stdlib/network.cl", 0, b""),
            (ROOT / "cli/tests/fixtures/stdlib/http_stream.cl", 0, b""),
            (ROOT / "cli/tests/fixtures/stdlib/formats.cl", 0, b""),
            (ROOT / "cli/tests/fixtures/stdlib/compression.cl", 0, b""),
            (ROOT / "cli/tests/fixtures/stdlib/calendar.cl", 0, b""),
            (ROOT / "cli/tests/fixtures/stdlib/profile.cl", 0, b""),
            (ROOT / "cli/tests/fixtures/stdlib/sql.cl", 0, b""),
            (TESTS / "tasks.cl", 0, b"213\n"), (TESTS / "fault.cl", 101, b"12"),
        ):
            obj = work / "app.o"
            env = dict(os.environ, CLUST_RUNTIME_LIB=str(work / "absent.a"),
                       CLUST_CARGO="/missing/cargo", CLUST_RUSTC="/missing/rustc")
            flags = ["--coli-only"] if coli else []
            run(compiler, "build", path, "--release", "--emit=object", *flags, "-o", obj, env=env)
            reports = []
            for provider in (reference, archive):
                exe = work / "app"
                run("clang", obj, provider, *LIBS, "-o", exe)
                rc, out, err = execute(exe, cwd=work)
                require((rc, out) == (code, output), f"{path}: {rc} {out!r} {err!r}")
                reports.append(err)
            require(reports[0] == reports[1], f"{path}: diagnostic mismatch")
        exe = work / "app"
        run(compiler, "build", TESTS / "tasks.cl", "--release", *flags, "-o", exe,
            env=dict(env, CLUST_RUNTIME_LIB=str(archive)))
        require(execute(exe) == (0, b"213\n", b""), "CLI link failed")
        bad = sp.run(
            [exe], env=dict(env, CLUST_IO_BACKEND="invalid"), capture_output=True, timeout=10)
        require(bad.returncode == 101 and b"unsupported I/O backend" in bad.stderr,
                "driver selection must fail before entering the frame")
        parts = []
        for name in ("file_step", "file_example"):
            part = work / (name + ".o")
            run(compiler, "build", HERE / (name + ".cl"), "--release",
                "--emit=object", *flags, "-o", part, env=env)
            parts.append(part)
        run("clang", *parts, archive, *LIBS, "-o", exe)
        require(execute(exe) == (0, b"42\n", b""), "Clust file host failed")
        native_library(work, compiler, archive, flags)
        text = modules["scheduler"]
        for name in ("calloc", "free", "realloc"):
            text = text.replace(f"@{name}(", f"@probe_{name}(")
        ir = work / "allocation.ll"
        ir.write_text(text)
        run("clang", "-O3", "-Wno-override-module", "-I", HERE, TESTS / "allocations.c",
            ir, archive, *LIBS, "-o", exe)
        run(exe, timeout=15)
        print(f"{'COLI-only' if coli else 'PURO'}: ABI, traces, yield allocations, "
              "cancellation, workers, files, service and sockets passed", flush=True)
        if sanitize:
            for kind in ("address", "thread"):
                checked(work, modules, kind)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, default=runtime.COMPILER)
    parser.add_argument("--reference", type=Path)
    parser.add_argument("--sanitizers", action="store_true")
    args = parser.parse_args()
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    if soft != resource.RLIM_INFINITY and soft < 512:
        resource.setrlimit(resource.RLIMIT_NOFILE, (512, hard))
    compiler = args.compiler.resolve()
    reference = args.reference or compiler.with_name("libclust_runtime.a")
    with tempfile.TemporaryDirectory(prefix="native-runtime-") as work:
        check(Path(work), compiler, reference.resolve(), args.sanitizers)
