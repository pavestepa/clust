"""Build or audit the independent Clust runtime archive without linking Rust."""
import argparse
from collections import Counter
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
COMPILER = ROOT / "target/release/clust"
ARCHIVE = ROOT / "target/release/libclust_leaf.a"
ABI = {
    "clust_worker_packet_v1", "clust_text_join_v1", "clust_text_finish_v1",
    "clust_shared_new_v1", "clust_shared_retain_v1", "clust_shared_drop_v1",
    "clust_shared_load_v1", "clust_shared_commit_v1",
}
PLATFORM = {
    "clust_leaf_text_head", "clust_leaf_mutex_size", "clust_leaf_mutex_init",
    "clust_leaf_mutex_lock", "clust_leaf_mutex_unlock", "clust_leaf_mutex_destroy",
}
LIBC = {"abort", "malloc", "calloc", "free", "memcpy", "memset", "memcmp", "bcmp"}
SYSTEM = {"_tlv_bootstrap", "__tls_get_addr", "_GLOBAL_OFFSET_TABLE_",
          "__stack_chk_fail", "__stack_chk_guard"}
MUTEX = {"pthread_mutex_" + action for action in ("init", "destroy", "lock", "unlock")}

# Separate members keep the dependency direction visible even when the linker
# would lazily skip a duplicate definition in a second archive.
MEMBERS = {
    "leaf_commit.o": ({"clust_shared_commit_v1"}, {"clust_leaf_commit"}),
    "leaf.o": ((ABI - {"clust_shared_commit_v1"}) | {"clust_leaf_commit"}, PLATFORM | LIBC),
    "leaf_platform.o": (PLATFORM, MUTEX | {"abort"}),
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def symbols(path, darwin):
    # Apple's nm may not read embedded bitcode from a newer rustc. Inspect
    # native symbols, the same interface used by the platform linker.
    flags = ["--no-llvm-bc"] if sys.platform == "darwin" else []
    output = subprocess.check_output(["nm", *flags, "-g", "-P", path], text=True)
    defined, imported = [], set()
    for line in output.splitlines():
        if not line.strip() or line.endswith(":"):
            continue
        name, kind, *_ = line.split()
        if darwin:
            name = name.removeprefix("_")
        if kind == "U":
            imported.add(name)
        else:
            defined.append(name)
    return defined, imported


def check_providers(paths, darwin, abi=ABI):
    counts = Counter(name for path in paths for name in symbols(path, darwin)[0] if name in abi)
    duplicate = sorted(name for name, count in counts.items() if count > 1)
    require(not duplicate, f"duplicate runtime providers for {duplicate}")
    missing = sorted(abi - counts.keys())
    require(not missing, f"missing runtime symbols {missing}")


def audit_archive(archive, darwin=None, ar=("ar",), members=MEMBERS, abi=ABI):
    if darwin is None:
        darwin = sys.platform == "darwin"
    check_providers([archive], darwin, abi)
    names = subprocess.check_output([*ar, "t", archive], text=True).splitlines()
    if names and names[0] in ("__.SYMDEF", "__.SYMDEF SORTED"):
        names.pop(0)
    require(sorted(names) == sorted(members), f"unexpected archive members {names}")
    with tempfile.TemporaryDirectory() as work:
        for name, (exports, allowed) in members.items():
            member = Path(work) / name
            member.write_bytes(subprocess.check_output([*ar, "p", archive, name]))
            defined, imported = symbols(member, darwin)
            require(sorted(defined) == sorted(exports), f"{name}: unexpected definitions {defined}")
            extra = sorted(imported - allowed - SYSTEM)
            require(not extra, f"{name}: forbidden dependencies {extra}")


def audit_ir(text):
    # Check before optimization. An accidental self-call may otherwise be
    # folded into a loop or resolved locally and vanish from nm -u.
    graph = {}
    current = None
    for line in text.splitlines():
        if line.startswith("define "):
            current = line.split("@", 1)[1].split("(", 1)[0]
            graph[current] = set()
        elif line == "}":
            current = None
        elif current is not None and re.search(r"\bcall\s", line):
            target = re.search(r"@([\w.]+)\(", line)
            require(target, f"indirect runtime call: {line}")
            callee = target.group(1)
            require(not callee.startswith("clust_") or callee in PLATFORM,
                    f"runtime recursion through {callee}")
            graph[current].add(callee)
    pending = {name: calls & graph.keys() for name, calls in graph.items()}
    while pending:
        leaves = {name for name, calls in pending.items() if not calls}
        require(leaves, f"recursive runtime calls in {sorted(pending)}")
        pending = {name: calls - leaves for name, calls in pending.items() if name not in leaves}


def emit(compiler, source, coli_only):
    cmd = [compiler, "emit-llvm", source, "--release"]
    if coli_only:
        cmd.append("--coli-only")
    env = dict(os.environ, CLUST_PURO="optimize", CLUST_SEMANTIC="a8.4",
               CLUST_RUNTIME_LIB="/missing/libclust_runtime.a",
               CLUST_CARGO="/missing/cargo", CLUST_RUSTC="/missing/rustc")
    return subprocess.check_output(cmd, text=True, env=env)


def build(compiler, output, coli_only=False):
    require(output.suffix == ".a" and output.name != "libclust_runtime.a",
            "choose a separate .a path for the Clust provider")
    text = emit(compiler, HERE / "leaf.cl", coli_only)
    audit_ir(text)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as temp:
        work = Path(temp)
        ir = work / "leaf.ll"
        ir.write_text(text)
        subprocess.run(["clang", "-O3", "-Wno-override-module", "-c", ir,
                        "-o", work / "leaf.o"], check=True)
        for name in ("leaf_platform", "leaf_commit"):
            subprocess.run(["clang", "-O3", "-std=c11", "-Wall", "-Wextra", "-Werror",
                            "-pthread", "-c", HERE / f"{name}.c", "-o", work / f"{name}.o"],
                           check=True)
        archive = work / "leaf.a"
        subprocess.run(["ar", "rcs", archive, *(work / name for name in MEMBERS)], check=True)
        audit_archive(archive)
        archive.replace(output)
    return text


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, default=COMPILER)
    parser.add_argument("-o", "--output", type=Path, default=ARCHIVE)
    parser.add_argument("--coli-only", action="store_true")
    parser.add_argument("--check", type=Path, nargs="+", metavar="ARCHIVE")
    args = parser.parse_args()
    try:
        if args.check:
            check_providers(args.check, sys.platform == "darwin")
            require(len(args.check) == 1, "expected one independent archive")
            audit_archive(args.check[0])
        else:
            build(args.compiler.resolve(), args.output, args.coli_only)
            print(f"Built {args.output}")
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"leaf runtime: {error}\n")
    print(f"Verified {len(ABI)} runtime symbols and {len(MEMBERS)} archive members")


if __name__ == "__main__":
    main()
