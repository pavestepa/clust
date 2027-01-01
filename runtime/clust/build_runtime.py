"""Build the complete native Clust provider and audit each archive member."""
import argparse
from pathlib import Path
import subprocess as sp
import tempfile

import build_leaf as leaf
from build_leaf import HERE, COMPILER, require

ARCHIVE = COMPILER.with_name("libclust_native_runtime.a")
SYSTEM = {"clust_std_" + k + "_v1" for k in (
    "init", "argc", "arg", "env", "cwd", "run", "open", "close", "read", "write",
    "stat", "mkdir", "remove", "list", "clock")}
SYNC = {"clust_std_" + k + "_v1" for k in ("state", "control", "exchange", "atomic_new", "atomic")}
NETWORK = {"clust_std_" + k + "_v1" for k in (
    "net_ip", "dns_start", "dns_next", "dns_drop", "net_new", "net_ctl", "net_open",
    "net_accept", "net_addr", "net_read", "net_write", "net_sendto", "net_tls")}
LIBRARY = {
    "compress": ("codec",),
    "crypto": ("crypto", "aead"),
    "profile": ("usage",),
    "regex": ("regex_new", "regex_ref", "regex_find"),
    "sql": ("sql_new", "sql_ref", "sql_init", "sql_control", "sql_bind", "sql_integer",
            "sql_real", "sql_bytes"),
    "xml": ("xml",),
}
EXPORTS = {obj: {"clust_std_" + k + "_v1" for k in names} for obj, names in LIBRARY.items()}
EXTRA = set().union(*EXPORTS.values())
ABI = leaf.ABI | SYSTEM | SYNC | NETWORK | EXTRA | {"clust_runtime_root_v1", "clust_runtime_root_v2", "clust_task_drop_v1", "clust_task_ready_v1"}
HOST = {"clust_io_frame_v3", "clust_io_resume_v3", "clust_runtime_root_v3", "clust_worker_loop", "clust_file_work", "clust_buffer_run",
        *("clust_table_" + k for k in ("new", "put", "get", "remove", "len", "drop"))}
POSIX = {"clust_gate_new", *("clust_posix_" + k + "_v1" for k in (
    "errno", "monotonic_ns", "scoped_thread", "with_worker", "key_create", "key_get",
    "key_bind", "key_take", "key_delete", "monitor_create", "monitor_destroy", "lock",
    "unlock", "signal", "broadcast", "wait"))}
PLATFORM = {"clust_" + k for k in (
    "worker_count", "thread_start", "thread_join", "worker_report", "driver_open",
    "driver_close", "driver_notify", "driver_wait", "driver_watch", "driver_unwatch",
    "tcp_socket", "tcp_close", "io_invalid", "driver_ring", "driver_event", "lease", "transfer", "would_block", "busy", "invalid")}
C = leaf.LIBC | {"__error", "__errno_location", "realloc", "close"}
THREADS = leaf.MUTEX | {"pthread_" + k for k in (
    "create", "join", "cond_init", "cond_wait", "cond_destroy", "cond_signal",
    "cond_broadcast", "key_create", "key_delete", "getspecific", "setspecific")}
RING = {"clust_ring_" + k for k in ("open", "close", "encode", "enter")}
OS = {"socket", "bind", "listen", "getsockname", "ntohs", "__stderrp", "stderr", "accept", "connect", "fcntl", "fprintf", "fwrite", "fputs",
      "getenv", "getsockopt", "setsockopt", "kevent", "kqueue", "perror", "pipe", "poll",
      "pread", "pwrite", "read", "recv", "send", "strcmp", "strtoul", "sysconf", "write",
      "fstat", "fstat$INODE64", "epoll_create1", "epoll_wait", "epoll_ctl", "htons", "htonl"}
DYNAMIC = C | {"dlclose", "dlopen", "dlsym", "pthread_once"}
MEMBERS = {
    "compress.o": (EXPORTS["compress"], DYNAMIC),
    "crypto.o": (EXPORTS["crypto"], DYNAMIC),
    "profile.o": (EXPORTS["profile"], C | {"getpid", "getrusage"}),
    "regex.o": (EXPORTS["regex"], C | {"newlocale", "uselocale", "freelocale", "memchr",
                                        "regcomp", "regexec", "regfree"}),
    "sql.o": (EXPORTS["sql"], DYNAMIC | {"memchr", "strlen"}),
    "xml.o": (EXPORTS["xml"], DYNAMIC | {"memchr", "strlen"}),
    **leaf.MEMBERS,
    "sync.o": (SYNC, C | leaf.MUTEX),
    "network.o": (NETWORK, C | THREADS | {
        "accept", "bind", "connect", "dlclose", "dlopen", "dlsym", "fcntl", "freeaddrinfo",
        "getaddrinfo", "getpeername", "getsockname", "getsockopt", "htons", "inet_ntop",
        "inet_pton", "listen", "lstat", "lstat$INODE64", "memchr", "poll", "pthread_detach",
        "pthread_once", "pthread_sigmask", "recvmsg", "send", "sendto", "setsockopt",
        "shutdown", "sigaddset", "sigemptyset", "sigismember", "sigpending", "sigtimedwait",
        "socket", "strlen", "strnlen", "unlink"}),
    "scheduler.o": ((ABI - leaf.ABI - SYSTEM - SYNC - NETWORK - EXTRA) | HOST, leaf.LIBC | {"realloc", "close"} | PLATFORM | POSIX | RING),
    "system.o": (SYSTEM, C | {
        "_NSGetEnviron", "environ", "clock_gettime", "closedir", "getcwd", "getenv",
        "memchr", "mkdir", "open", "opendir", "opendir$INODE64", "posix_spawnp",
        "read", "readdir", "readdir$INODE64", "rmdir", "stat", "stat$INODE64",
        "strchr", "strcmp", "strlen", "unlink", "waitpid", "write"}),
    "posix.o": (POSIX, C | THREADS | {"clock_gettime"}),
    "platform.o": (PLATFORM, C | THREADS | OS | {"clust_ring_open", "clust_ring_close"}),
    "ring.o": (RING, C | {"syscall", "mmap", "munmap", "htons", "htonl"}),
}


def audit(path, darwin=None, ar=("ar",)):
    leaf.audit_archive(path, darwin, ar, MEMBERS, ABI)


def sources(compiler, coli_only):
    sync = leaf.emit(compiler, HERE / "leaf.cl", coli_only)
    leaf.audit_ir(sync)
    scheduler = leaf.emit(compiler, HERE / "scheduler.cl", coli_only)
    # Resume and worker entries are indirect by design. No compiler-generated
    # code in the scheduler may start a nested runtime or use managed tasks.
    for name in ABI:
        require(f"declare void @{name}(" not in scheduler and
                not any(f"@{name}(" in line and "call " in line
                        for line in scheduler.splitlines()), f"recursive provider: {name}")
    return {"leaf": sync, "scheduler": scheduler}


def openssl_includes():
    try:
        return sp.check_output(["pkg-config", "--cflags-only-I", "openssl"],
                               stderr=sp.DEVNULL, text=True).split()
    except (FileNotFoundError, sp.CalledProcessError):
        return []


def build(compiler=COMPILER, output=ARCHIVE, coli_only=False):
    require(output.suffix == ".a" and output.name not in ("libclust_runtime.a", "libclust_leaf.a"),
            "use a distinct .a path for the native Clust archive")
    output.parent.mkdir(exist_ok=True, parents=True)
    modules = sources(compiler, coli_only)
    with tempfile.TemporaryDirectory(dir=output.parent) as temp:
        work = Path(temp)
        for obj in MEMBERS:
            stem = Path(obj).stem
            if stem in modules:
                src = work / (stem + ".ll")
                src.write_text(modules[stem])
                flags = ["-Wno-override-module"]
            else:
                src = HERE / (stem + ".c")
                flags = ["-std=c11", "-Wall", "-Wextra", "-Werror", "-pthread"]
            if stem in ("network", "crypto"):
                flags.extend(openssl_includes())
            sp.run(["clang", "-O3", *flags, "-c", src, "-o", work / obj], check=True)
        archive = work / "runtime.a"
        sp.run(["ar", "rcs", archive, *(work / obj for obj in MEMBERS)], check=True)
        audit(archive)
        archive.replace(output)
    return modules


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, default=COMPILER)
    parser.add_argument("-o", "--output", type=Path, default=ARCHIVE)
    parser.add_argument("--coli-only", action="store_true")
    parser.add_argument("--check", type=Path)
    args = parser.parse_args()
    if args.check:
        audit(args.check)
    else:
        build(args.compiler.resolve(), args.output, args.coli_only)
    print(f"Verified {len(ABI)} native symbols in {args.check or args.output}")
