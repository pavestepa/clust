"""Reproducible differential checks against the pinned Rust compiler."""
import argparse
import collections
from concurrent.futures import ThreadPoolExecutor
import hashlib
import itertools
import json
import os
from pathlib import Path
import platform
import random
import shutil
import stat
import struct
import subprocess
import tarfile
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "target/puro-compiler"
REFERENCE = OUT / "reference"
BASE = "1fcb467c05262b6a9539cca29259ff76305bf66c"
BIN = OUT / "reference-target/release/clust"
RUNTIME = BIN.with_name("libclust_runtime.a")
HOST = ROOT / "target/release/clust"
HOST_EDITS = [
    "compiler/rust/core/src/" + path for path in (
        "llvm.rs", "llvm/layout.rs", "llvm/glue.rs", "llvm/vector.rs",
        "llvm/weak.rs", "mir/objects.rs", "puro/regions/fields.rs",
    )
]
HOST_EDITS += ["compiler/rust/frontend/src/modules/builtins.rs", "stdlib/char.cl"] + [
    "compiler/rust/core/src/" + path for path in (
        "check/consume.rs", "check/generics.rs", "check/entries/specialization.rs", "check/declarations.rs", "check/text.rs", "llvm/operations.rs", "interpret/expressions/operators.rs",
        "mir/interpret/operations.rs", "mir/verify/raw_operations.rs", "mir/copy_in_out.rs", "rust/operations.rs",
    )
]
HOST_TESTS = ["compiler/rust/core/tests/constructor_consumption.rs", "compiler/rust/core/tests/generics.rs", "compiler/rust/core/tests/unicode_scalar.rs", "compiler/rust/core/src/mir/calls.rs",
              "compiler/rust/core/tests/var_parameters.rs",
              "cli/tests/commands.rs", "cli/tests/commands/managed_vectors.rs",
              "cli/tests/commands/managed_allocations.c"]
ORACLE = OUT / "oracle-target/release/puro-compiler-oracle"
PROJECT_ORACLE = ORACLE.with_name("puro-project-oracle")
ARCHIVES = HERE / "checkpoints/archives"
MODES = ("off", "analyze", "optimize")


def digest(data):
    return hashlib.sha256(data).hexdigest()


def sha(path):
    return digest(path.read_bytes())


def git(*args):
    return subprocess.check_output(["git", "-C", str(ROOT), *args])


def save_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")


def env(mode, runtime=RUNTIME):
    result = {k: v for k, v in os.environ.items() if not k.startswith("CLUST_")}
    return dict(result, CLUST_PURO=mode, CLUST_RUSTC=str(OUT / "missing-rustc"),
                CLUST_CARGO=str(OUT / "missing-cargo"), CLUST_RUNTIME_LIB=str(runtime))


def run(args, cwd=REFERENCE, data=None, mode="optimize", timeout=120):
    runtime = HOST.with_name(RUNTIME.name) if args[0] == HOST else RUNTIME
    return subprocess.run([str(x) for x in args], cwd=cwd, input=data,
                          capture_output=True, timeout=timeout, env=env(mode, runtime))


def archive_base(dest):
    dest.mkdir(parents=True, exist_ok=True)
    if any(dest.iterdir()):
        raise ValueError(f"destination must be empty: {dest}")
    with subprocess.Popen(["git", "-C", str(ROOT), "archive", BASE],
                          stdout=subprocess.PIPE) as archive:
        subprocess.run(["tar", "-xf", "-"], cwd=dest, stdin=archive.stdout, check=True)
        archive.stdout.close()
        if archive.wait():
            raise RuntimeError("git archive failed")


def blob(data):
    return struct.pack("<Q", len(data)) + data


def request(source, path, text):
    return b"PC01" + struct.pack("<Q", source) + blob(path) + blob(text)


def records(data):
    if data[:4] != b"PR01":
        raise ValueError("invalid PR01 magic")
    offset = 4
    result = []
    while offset + 9 <= len(data):
        tag = data[offset]
        length, = struct.unpack_from("<Q", data, offset + 1)
        end = offset + 9 + length
        if end > len(data):
            raise ValueError("truncated record")
        payload = data[offset + 9:end]
        offset = end
        if tag == 255:
            if payload or offset != len(data):
                raise ValueError("invalid terminator")
            return result
        result.append((tag, payload))
    raise ValueError("missing terminator")


def compare(expected, actual):
    left, right = records(expected), records(actual)
    for i, (a, b) in enumerate(itertools.zip_longest(left, right)):
        if a != b:
            raise AssertionError(f"record {i}: expected {a!r}; actual {b!r}")


def response(*items):
    return b"PR01" + b"".join(bytes([tag]) + blob(data) for tag, data in
                              (*items, (255, b"")))


def selftest():
    sample = response((2, b"span-01"), (3, b"note"), (4, b"success"), (4, b"unwind"))
    compare(sample, sample)
    changes = [
        response((2, b"span-02"), (3, b"note"), (4, b"success"), (4, b"unwind")),
        response((2, b"span-01"), (4, b"success"), (4, b"unwind")),
        response((2, b"span-01"), (3, b"note"), (4, b"unwind"), (4, b"success")),
        sample[:-1],
    ]
    for changed in changes:
        try:
            compare(sample, changed)
        except (ValueError, AssertionError):
            continue
        raise AssertionError("comparator accepted a deliberate mismatch")

    with tempfile.TemporaryDirectory(dir=OUT) as directory:
        d = Path(directory)
        base = d / "base"
        base.mkdir()
        (base / "modified").write_text("before")
        (base / "deleted").write_text("delete me")
        current = d / "current"
        shutil.copytree(base, current)
        (current / "modified").write_text("after")
        (current / "deleted").unlink()
        (current / "new").write_text("new file")
        (current / "new").chmod(0o755)
        snapshot = d / "test.tar.gz"
        pack(current, ["modified", "deleted", "new"], snapshot)
        restored = d / "restored"
        shutil.copytree(base, restored)
        restore(restored, snapshot)
        assert describe(restored, ["modified", "deleted", "new"]) == describe(
            current, ["modified", "deleted", "new"])
        assert (base / "deleted").read_text() == "delete me"
    print("Comparator and add/modify/delete recovery tests passed")


def describe(directory, paths):
    result = {}
    for rel in sorted(set(paths)):
        path = directory / rel
        if path.is_file() and not path.is_symlink():
            result[rel] = {"sha256": sha(path), "mode": stat.S_IMODE(path.stat().st_mode)}
        elif not path.exists() and not path.is_symlink():
            result[rel] = None
        else:
            raise ValueError(f"unsupported snapshot path: {path}")
    return result


def pack(directory, paths, output):
    import io
    manifest = describe(directory, paths)
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists():
        raise FileExistsError(output)
    with tarfile.open(output, "x:gz") as archive:
        data = json.dumps({"base": BASE, "files": manifest}, sort_keys=True).encode()
        info = tarfile.TarInfo("manifest.json")
        info.size = len(data)
        archive.addfile(info, io.BytesIO(data))
        for rel, item in manifest.items():
            if item is not None:
                archive.add(directory / rel, arcname="files/" + rel, recursive=False)
    return manifest


def restore(dest, snapshot):
    # Only use on a disposable directory containing the pinned base.
    with tarfile.open(snapshot) as archive:
        manifest = json.load(archive.extractfile("manifest.json"))
        if manifest["base"] != BASE:
            raise ValueError("wrong snapshot base")
        for rel, item in manifest["files"].items():
            if Path(rel).is_absolute() or ".." in Path(rel).parts:
                raise ValueError("invalid snapshot path")
            path = dest / rel
            if item is None:
                if path.exists():
                    path.unlink()
                continue
            data = archive.extractfile("files/" + rel).read()
            if digest(data) != item["sha256"]:
                raise ValueError(f"corrupt snapshot file: {rel}")
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
            path.chmod(item["mode"])
        if describe(dest, manifest["files"]) != manifest["files"]:
            raise AssertionError("restored tree does not match manifest")
        # Old snapshots contain real files here. A promoted tree stores the
        # canonical files once and exposes them through two fixed aliases.
        for name in ("bundle.py", "io.c"):
            alias = dest / "performance/puro-compiler" / name
            if manifest["files"].get("compiler/" + name) and not alias.exists():
                alias.parent.mkdir(parents=True, exist_ok=True)
                alias.symlink_to("../../compiler/" + name)


def snapshot(name):
    paths = ["docs/README.md", "docs/architecture.md", "docs/implementation-status.md",
             "docs/native-compiler-checkpoints.md",
             "docs/research/compiler-in-clust.md"] + HOST_EDITS + HOST_TESTS
    for day in ("2026-12-16", "2026-12-17"):
        results = ROOT / "performance/results" / day / "puro-compiler"
        paths += [str(p.relative_to(ROOT)) for p in results.rglob("*")
                  if p.is_file() and p.suffix != ".writing" and "__pycache__" not in p.parts]
    # Restore the promoted compiler on the pinned base, including deletions
    # at the old Rust paths. The flat package can be staged from compiler/src.
    paths += ["Cargo.toml", "Cargo.lock", "lsp/Cargo.toml"]
    for folder in (ROOT / "compiler", ROOT / "cli", HERE):
        prefix = str(folder.relative_to(ROOT)) + "/"
        paths += git("ls-tree", "-r", "--name-only", BASE, "--", prefix).decode().splitlines()
        paths += [str(p.relative_to(ROOT)) for p in folder.rglob("*")
                  if p.is_file() and p not in (HERE / "bundle.py", HERE / "io.c")
                  and not p.is_relative_to(ARCHIVES) and not p.is_relative_to(HERE / "clust")
                  and "__pycache__" not in p.parts and "target" not in p.parts]
    output = ARCHIVES / (name + ".tar.gz")
    manifest = pack(ROOT, paths, output)
    with tempfile.TemporaryDirectory(dir=OUT) as directory:
        dest = Path(directory)
        archive_base(dest)
        restore(dest, output)
        assert describe(dest, manifest) == manifest
    receipt = {"base": BASE, "archive": str(output), "sha256": sha(output),
               "files": manifest, "restored_and_verified": True}
    save_json(output.with_suffix(".json"), receipt)
    print(f"Verified snapshot {output}: {receipt['sha256']}")


def inventory(compiler=BIN):
    paths = [p for p in git("ls-tree", "-r", "--name-only", BASE, "--",
                            "examples", "performance").decode().splitlines()
             if p.endswith(".cl")]
    assert len(paths) == 107
    raw = OUT / ("inventory" if compiler == BIN else "host-inventory")
    raw.mkdir(exist_ok=True)
    entries = []
    counts = collections.Counter()
    for path in paths:
        entry = {"path": path, "sha256": sha(REFERENCE / path),
                 "kind": "standalone", "package": "app", "results": {}}
        results = {}
        for command, mode in [("syntax", "optimize"), ("check", "optimize")] + [
            ("emit-llvm", m) for m in MODES
        ]:
            key = command + "-" + mode
            args = [compiler, command, path, "--release", "--overflow-checks=on"]
            first = run(args, mode=mode)
            second = run(args, mode=mode)
            triple = (first.returncode, first.stdout, first.stderr)
            assert triple == (second.returncode, second.stdout, second.stderr), (path, key)
            results[key] = triple
            stem = raw / path / key
            stem.parent.mkdir(parents=True, exist_ok=True)
            stem.with_suffix(".stdout").write_bytes(first.stdout)
            stem.with_suffix(".stderr").write_bytes(first.stderr)
            entry["results"][key] = {
                "argv": [str(x) for x in args[1:]], "mode": mode,
                "status": first.returncode, "stdout_sha256": digest(first.stdout),
                "stderr_sha256": digest(first.stderr),
            }
            if first.returncode == 0:
                counts[(path.split("/")[0], key)] += 1
        assert results["emit-llvm-off"] == results["emit-llvm-analyze"], path
        entries.append(entry)
    expected = {"examples": (43, 43, 35, 35, 35), "performance": (64, 60, 60, 60, 60)}
    keys = ["syntax-optimize", "check-optimize", *["emit-llvm-" + m for m in MODES]]
    totals = {group: [counts[group, key] for key in keys] for group in expected}
    if compiler == BIN:
        assert totals == {k: list(v) for k, v in expected.items()}, totals
    deps = {str(p.relative_to(REFERENCE)): sha(p) for p in
            sorted(REFERENCE.glob("stdlib/*.cl"))}
    manifest = {
        "base": BASE, "reference_tree": git("rev-parse", BASE + "^{tree}").decode().strip(),
        "binary_sha256": sha(compiler), "runtime_sha256": sha(compiler.with_name(RUNTIME.name)),
        "stdlib_dependencies": deps, "platform": platform.platform(),
        "rustc": subprocess.check_output(["rustc", "-Vv"], text=True).strip(),
        "clang": subprocess.check_output(["clang", "--version"], text=True).strip(),
        "entries": entries, "columns": keys, "totals": totals, "repeats": 2}
    save_json(raw.with_suffix(".json"), manifest)
    print(json.dumps(totals))
    return manifest


def host_check():
    """Keep the original C0 baseline and the managed host in separate trees."""
    prepare()
    baseline = OUT / "inventory.json"
    before = json.loads(baseline.read_text()) if baseline.exists() else inventory()
    assert before["base"] == BASE and before["binary_sha256"] == sha(BIN)
    after = inventory(HOST)
    assert len(before["entries"]) == len(after["entries"]) == 107
    assert before["stdlib_dependencies"] == after["stdlib_dependencies"]
    assert before["runtime_sha256"] == after["runtime_sha256"]
    changes = collections.defaultdict(list)
    for old, new in zip(before["entries"], after["entries"]):
        path = old["path"]
        assert path == new["path"] and old["sha256"] == new["sha256"]
        for key, result in old["results"].items():
            updated = new["results"][key]
            if result == updated:
                continue
            assert key.startswith("emit-llvm-"), (path, key)
            assert not (result["status"] == 0 and updated["status"] != 0), (path, key)
            change = "added" if result["status"] != updated["status"] else (
                "diagnostic" if result["status"] else "ir")
            changes[change + "-" + key].append(path)
    report = {key: after[key] for key in ("base", "reference_tree", "binary_sha256",
              "runtime_sha256", "platform", "rustc", "clang", "columns", "totals", "repeats")}
    report.update(reference_sha256=sha(BIN), reference_totals=before["totals"],
                  files=describe(ROOT, HOST_EDITS + HOST_TESTS), changes=changes)
    save_json(OUT / "host-comparison.json", report)
    print(json.dumps({key: len(paths) for key, paths in changes.items()}))
    examples = {
        "clust_animals": (5, b"20\n10\n30\n10\n"),
        "clust_continuations_resources": (0, b"40\n1\n1\n"),
        "clust_iteration": (16, b"8\n9\n"),
        "owned_buffer": (7, b""),
    }
    expected = {}
    for mode in MODES:
        expected["added-emit-llvm-" + mode] = [f"examples/{s}/main.cl" for s in examples]
        expected["diagnostic-emit-llvm-" + mode] = ["examples/clust_weak_identity/main.cl"]
    assert changes == expected, changes
    with tempfile.TemporaryDirectory(dir=OUT) as directory:
        report["executions"] = {}
        for mode in ("off", "optimize"):
            for name, (status, stdout) in examples.items():
                binary = Path(directory) / (name + "-" + mode)
                source = f"examples/{name}/main.cl"
                build = run([HOST, "build", source, "--release", "--overflow-checks=on",
                             "-o", binary], mode=mode)
                assert build.returncode == 0 and binary.is_file(), build.stderr
                result = run([binary], mode=mode)
                assert (result.returncode, result.stdout, result.stderr) == (
                    status, stdout, b""), (name, mode, result)
                report["executions"][binary.name] = {"status": status, "stdout": stdout.decode()}
    report["assembled"] = assembled(compare_host=True)
    report["probes"] = {}
    for name in ("byte-buffer", "owned-text", "owned-tokens", "scalars"):
        check = probe(name)
        report["probes"][name] = {
            "sha256": check["sha256"],
            "passing_runs": {mode: len(row["run"]) for mode, row in check["modes"].items()}}
    save_json(OUT / "host-comparison.json", report)
    print("Managed host checks passed")


def assembled(compare_host=False):
    """Follow the pinned Todo source composition rules without starting a database."""
    destination = OUT / "assembled"
    destination.mkdir(exist_ok=True)
    todo = REFERENCE / "performance/todo"
    main = (todo / "clust/main.cl").read_text()
    router = (todo / "clust/postgres.cl").read_text()
    postgres = main[:main.index("// A record holds")] + router + "\n" + main[main.index("fn read_header"):]
    pg = todo / "async_pg"
    http = "use core.http.{body_length_prefix, find_byte, decimal, response_head};\n"
    http += (pg / "codec.cl").read_text().replace("todo_codec", "native_puro_codec")
    http += (pg / "http.cl").read_text().replace("todo_http", "native_puro_http")
    report = {}
    for name, source in [("postgres", postgres), ("native-http", http)]:
        path = destination / (name + ".cl")
        path.write_text(source)
        report[name] = {"input_sha256": sha(path), "modes": {}}
        for mode in MODES:
            args = [BIN, "emit-llvm", path, "--release", "--overflow-checks=on"]
            result = run(args, mode=mode)
            repeat = run(args, mode=mode)
            assert (result.returncode, result.stdout, result.stderr) == (
                repeat.returncode, repeat.stdout, repeat.stderr)
            assert result.returncode == 0, (name, mode, result.stderr)
            (destination / f"{name}-{mode}.ll").write_bytes(result.stdout)
            if compare_host:
                candidate = run([HOST, *args[1:]], mode=mode)
                (destination / f"{name}-{mode}-host.ll").write_bytes(candidate.stdout)
                assert (candidate.returncode, candidate.stdout, candidate.stderr) == (
                    result.returncode, result.stdout, result.stderr), (name, mode, candidate.stderr)
            report[name]["modes"][mode] = digest(result.stdout)
        assert report[name]["modes"]["off"] == report[name]["modes"]["analyze"]
    save_json(destination / "manifest.json", report)
    print("Both assembled Todo inputs emitted reproducible native IR in all three modes")
    return report


def native_smoke():
    with tempfile.TemporaryDirectory(dir=OUT) as directory:
        for mode in ("off", "optimize"):
            source = REFERENCE / "examples/typed_array/main.cl"
            expected = run([BIN, "emit-llvm", source, "--release", "--overflow-checks=on"], mode=mode)
            assert expected.returncode == 0, expected.stderr
            binary = Path(directory) / mode
            result = run([BIN, "build", source, "--release", "--overflow-checks=on", "-o", binary], mode=mode)
            assert result.returncode == 0 and binary.is_file(), result.stderr
            result = run([binary], mode=mode)
            assert (result.returncode, result.stdout, result.stderr) == (14, b"", b"")
    print("Native smoke control passed in both host modes")


def prepare():
    if REFERENCE.exists():
        if not (REFERENCE / "Cargo.lock").is_file():
            raise ValueError("incomplete reference archive")
    else:
        archive_base(REFERENCE)
    for cwd, target, args in [
        (REFERENCE, BIN.parent.parent, ["build", "--release", "-p", "clust", "-p", "clust-runtime"]),
        (ROOT, HOST.parent.parent, ["build", "--release", "-p", "clust", "-p", "clust-runtime"]),
        (HERE / "oracle", ORACLE.parent.parent, ["build", "--release"]),
        (HERE / "oracle/matched", ORACLE.parent.parent, ["build", "--release"]),
    ]:
        subprocess.run(["cargo", *args, "--locked", "--offline"], cwd=cwd,
                       env=dict(os.environ, CARGO_TARGET_DIR=str(target)), check=True)


def oracle_test():
    for text in [b"", b"word\r\n@", "aé\r\n'λ'".encode(), b"/* open", b"0x;next"]:
        data = request(4, b"case.cl", text)
        first = run([ORACLE], data=data)
        second = run([ORACLE], data=data)
        assert first.returncode == second.returncode == 0
        assert first.stderr == second.stderr == b""
        compare(first.stdout, second.stdout)
        parsed = records(first.stdout)
        assert sum(tag == 1 for tag, _ in parsed) == len(text) + 1
        eof = [p for tag, p in parsed if tag == 2][-1]
        assert eof == struct.pack("<QQQBQ", 4, len(text), len(text), 8, 0)
    for malformed in [b"", request(4, b"x", b"abc")[:-1],
                      request(4, b"x", b"\xff"), request(4, b"x", b"abc") + b"x"]:
        result = run([ORACLE], data=malformed)
        assert result.returncode == 2 and not result.stdout
    print("Frozen Rust oracle transport and deterministic records passed")


def source_cases():
    cases = [
        request(0, b"", b""),
        request(4, b"case.cl", b"word\r\n@"),
        request(1, "é🌍.cl".encode(), "aé\r\n'λ'\r中\n🌍".encode()),
        request(1024, b"nul\x00.cl", b"\xef\xbb\xbf\x00\r\n\r\r\n\n"),
    ]
    scalars = [0, 0x7f, 0x80, 0x7ff, 0x800, 0xd7ff, 0xe000, 0xffff, 0x10000, 0x10ffff]
    for value in scalars:
        encoded = chr(value).encode()
        cases.append(request(7, b"boundary.cl", b"\r" + encoded + b"\n" + encoded))
        for length in range(1, len(encoded)):
            cases.append(request(7, b"truncated.cl", encoded[:length]))
    rng = random.Random(1601)
    for _ in range(40):
        chars = rng.choices(["\r", "\n", "a", "\x00", "\ufeff", "é", "λ", "中", "🌍"], k=64)
        cases.append(request(rng.randrange(1025), b"random.cl", "".join(chars).encode()))
        cases.append(request(4, b"invalid.cl", rng.randbytes(12)))
    for value in [b"\x80", b"\xc0\x80", b"\xe0\x80\x80", b"\xed\xa0\x80",
                  b"\xf0\x80\x80\x80", b"\xf4\x90\x80\x80", b"\xf5\x80\x80\x80",
                  b"\xe2a\x80", b"\xe2\x82a"]:
        cases.extend([request(4, b"invalid.cl", value), request(4, value, b"")])
    complete = request(4, b"case.cl", "aé\r\n".encode())
    cases += [complete[:i] for i in range(len(complete))]
    cases += [complete + b"x", request(1025, b"x", b""),
              b"PC01" + struct.pack("<QQQ", 0, 2**64 - 1, 0),
              b"PC01" + struct.pack("<QQQ", 0, 0, 2**64 - 1),
              b"PC02" + complete[4:]]
    return [b"PS" + case[2:] if case.startswith(b"PC") else case for case in cases]


def lexer_cases():
    fixed = [
        "", "word\r\n@", "\ufefflet x = 'λ'\r\n/* a\r/* b */\n*/x",
        "0xFF 0o17 0b10 1_000 1.25e-3 7E2 1..2 >>= ... =>",
        "\"a\\n\\x7f\\u{1F600}\" '\\u{3bb}'",
        "/* open", "/*a/* b */c */", "// world\r\nabc", "λ😀", "a\x00b",
        "0x 0b2 1__2 2_ 1e 1e+ 3u8 1.0abc 1.2_e3 11u64 2u64x",
        "-> <<= >>= ... ..= => == != <= >= && || << >> += -= *= /= %= .* &= |= ^= ..",
        "('ab' '' '\\x80' '\\u{d800}' '\\u{110000}' '\\u{}' '\\q' \"open\nnext",
        "'\\u{10ffff}' '\\u{0000001}' '\\u{000000}' '\\x7F' '\\x0z'",
    ]
    for text in fixed:
        yield request(4, "é🌍.cl".encode(), text.encode())
    for directory in ("examples", "performance", "stdlib"):
        for path in sorted((REFERENCE / directory).rglob("*.cl")):
            yield request(1, str(path.relative_to(REFERENCE)).encode(), path.read_bytes())
    for path in sorted((HERE / "clust").glob("*.cl")):
        yield request(2, path.name.encode(), path.read_bytes())
    for chars in itertools.product("aλ\x00\r\n'\"\\/*0\x60😀", repeat=3):
        yield request(0, b"short.cl", "".join(chars).encode())


def module_cases():
    cases = ["", ";;", "mod a;", "pub mod tree {}", "mod a; mod b { pub mod c; }",
             "mod a\n;\r\nmod b {;mod child {};;}", "mod a {", "mod a", "mod",
             "mod a { mod b {} ", "mod a; }", "mod 23;", "mod a {mod x; @ }", "mod λ;",
             "pub mod a {pub mod b { mod c; } mod d; }", "mod a { mod b { } mod c;", "pub mod a.b;"]
    for depth in (1, 2, 30, 31, 32, 33, 34, 128):
        cases.extend(["mod a {" * depth + "mod end;" + "}" * depth,
                      "mod a {" * depth + "}" * depth])
    for name in ("fn let var return break continue if else while loop match class struct enum "
                 "interface constructor destructor const new unsafe extern mod use export from "
                 "public private weak ref as true false this import virtual override async await "
                 "task_scope transfer owns type self super crate pub ... .. ..= ?").split():
        cases.append("mod " + name + ";")
    cases += ["pub(crate) mod a;", "pub(self) use self;", "pub(super) mod a {use b;}",
              "pub(in crate.a.b) mod a;", "pub(in super.x) use y;", "pub(in other) mod a;",
              "pub(crate.x) mod a;", "pub() mod a;", "pub(mod) use x;", "use a;",
              "use *;", "use a.*;", "use a. *;", "use a.{self, x as y, b.{c, d}, *};",
              "use self.x as a;", "use core.weak;", "use core.{x, weak.T};", "use weak;",
              "use {};", "use a.{b,};", "use a.{b c};", "use a as;", "use a",
              "use a.{b as fn};", "use a..b;", "use a.\n{b,\n c as y};", "use a.{};",
              "use core.weak.T as t", "pub use self.x; mod a { use b; }"]
    for depth in (30, 31, 32, 33):
        cases.append("use " + "a." * depth + "b;")
        cases.append("use " + "{" * depth + "b" + "}" * depth + ";")
    cases += ["enum E {}", "pub enum V<T> { A, B(T), C { a: T, b: i32 }, }",
              "mod a { pub(crate) enum V<T: A & B<C>, U = D<T>> { A(), B{}, C(U,T) } }",
              "enum E<const N: usize> {}", "enum E<const N: u32> {}", "enum E<A=B,C>{}",
              "enum E<T,>{X(T,)}", "enum E<> {}", "enum E{X(a: T)}", "enum E{X{a}}",
              "enum E { A B }", "enum E { A, A }", "enum E{A{a:B,}}", "enum E<A:B<C>>{}"]
    for typ in ("A", "A.B.weak", "self.A", "!", "weak A", "A<B<C>>", "A<B<C<D>>>",
                "A<B, C<D>,>", "i32<A>", "T<>", "T<A", "T<,>", "()", "(A)", "(A,)",
                "(A,B)", "((A),B)", "((T,))", "(var A)", "(var A,)","(var T, U) => !",
                "() => async", "() => async A", "unsafe (T) => U", "unsafe A", "var *T",
                "*A", "A<weak B>", "A<() => async>", "A<\nB,\nC\n>", "A.", "T<weak>"):
        cases.append("enum E { X(" + typ + ") }")
    for depth in (30, 31, 32, 33):
        cases.append("enum E{X(" + "T<" * depth + "A" + ">" * depth + ")}")
    cases += ["enum E<const N: usize = 1+2*3> { X({T;N}) }",
              "enum E { X(Array<A, 4>, T<N+1>, T<-2>, {u8; 3 * (4+5)}) }",
              "const X: A<B<C>>=1;", "const X: A<B>=1;", "const X: A<B<C> >=1;",
              "pub const A: i32 = 1\nconst B: usize = 2;", "mod m {const K: bool = false}",
              "const A = 1;", "const K: u8 = ;", "const K: u8 = 0 1;"]
    for expression in ("1", "3.14", "'λ'", '"abc"', "true", "self", "()", "(x)",
                       "(x,)", "(1,2)", "[1,2,]", "{1,2}", "a.0", "a.b(1,x)[2]",
                       "a\n.b()", "a as i32 + 2", "1 +\n 2", "x < y < z", "(x < y) == z",
                       "x = y += 1", "x + y * z", "!!flag", "-x as i32", "x?", "a..b",
                       "a.*", "*a", "&x", "new A()", "a[1", "(x", "a(1,2", "a +"):
        cases.append("const X: T = " + expression + ";")
    for a, b in itertools.product(("=", "||", "&&", "<", "|", "^", "&", "<<", "+", "*"), repeat=2):
        cases.append(f"const V: i32 = a {a} b {b} c;")
    cases += ["fn main() {}", "pub fn f(var x:i32,y:T,):T { return y; }",
              "fn f<T: A & B>(v:T): T {return v;}", "fn f(self) {}", "unsafe fn f() {}",
              "fn f() -> i32 { return 1; }", "fn f(): async {}", "fn f(): async {i32; 2} {return [1,2];}",
              "fn f(): async {let x: A<B<C>>=1;}", "fn f(): async i32 {return 1;}",
              "fn f((a,b): (T,U)) {let _ = a;}", "fn f(var a:T) {var a;}",
              "fn f() { let (a, b) = (4, 5); return; }", "fn f(){let {a,..} = x;}",
              "fn f(){let {..,..} = x;}", "fn f(){let ref x = value;}", "fn f(){let var _ = 1;}",
              "fn f(){var x: i32=1; loop {x+=1; if x>5 {break;} continue;}}",
              "fn f(){while a { x(); }}", "fn f(){unsafe* { call(); }}", "fn f(){unsafe {}}",
              "fn f(){if a {b();} else if c {d();} else {e();}}", "fn f(){if let x = y {}}",
              "fn f(){let x=if a { 1 } else { 2 };}", "fn f(){return 2}", "fn f(){",
              "fn f(){x()}", "fn f(){return\n1;}", "fn f(){return;}", "fn f(a: T, ){}"]
    for value in ("f<A<B>>(x)", "obj.g<A, B>(x,y)", "f<A>", "T<A>.Some(x)",
                  "a < b >> c", "a < b >= c", "a < b >>= c", "a < b + c", "a < b<c>> + z",
                  "f<A<B<C>>, 2>(x)", "f<T>(g<T>(1))", "f < A<B>>= n"):
        cases.append("fn f(){return " + value + ";}")
    for arms in ("", "A.X(x) if x>0 => x, A.Y => 0,", "A.X{a, b:c, ..} => c, _ => 0",
                 "A.X{var x} => x", "A.X{..,..} => x", "A.X{var a:b} => b", "A.X(a,..,..) => x",
                 "1 => true, -2 => false, _ => { call(); 1 }", "true => 1, false => 2",
                 "var A.X(x) => x", "A.X(x) => match x { _ => 1 }", "x if x == 3 => x",
                 "-false => 1", "-abc => 1", "x -> x", "x => 1 y => 2"):
        cases.append("fn f(){return match v {" + arms + "};}")
    cases += ["class A {}", "struct A {new(){}}", "class A {new(){} new(){}}",
              "class A {new(){return;}}", "class A{new(){let f = () => i32 {return 1;};}}",
              "class A {pub x:i32, weak y:T; new(){} drop(){}}",
              "class A<T>: B<T>, C { new(){} pub read(self):T {return self.x;} }",
              "class A{new(){} const N:usize=2;}", "class A {fn new() {}}",
              "class A{new(){} fn f(x:T,self){}}", "class A{new(){} unsafe fn f(){}}",
              "class A{new(){} pub fn make():A {return A.new();}}",
              "interface I<T> {fn read(self):T; fn set(var self,v:T);}",
              "interface I{read(self):i32 {return 1;}}",
              "fn f(){let g = (x:i32) => i32 {return x;};}", "fn f(){let x=fn(){};}",
              "fn f(){let x=var () => {return;};}", "fn f(){let x=var a;}",
              "fn f(){let a=moda.A<T>.new(1);}", "fn f(){foo().new();}"]
    cases += ['extern "C" fn get(): i32;', 'extern "C" unsafe fn put(x:i32);',
              'extern "C" { fn get(): i32; fn put(x: i32); }',
              'pub extern "C" fn get(): i32 {return 1;}', 'extern "C" fn bad() {}',
              'extern "Rust" fn foo();', '#[rust("lib.f")] extern "Rust" fn foo();',
              'extern "C" fn f<T>();', 'extern "C" fn f(): async;', 'extern "Java" fn foo();',
              '[Copy, Eq] struct A { new(){} }', '[Clone] fn f(){}', '[Copy, Copy] class A{}',
              '#[repr(C)] struct A { new(){} }', '#[wrong] fn f(){}', '#[Copy] enum A{X}']
    cases += ["fn f(){let count = shared 0; count.edit(n => { n += 1; }); return count.read(n => n);}",
              "fn f(){let x: shared i32 = shared 3; return x.read(n => n + 1);}",
              "fn f(){let x = shared true; x.edit(t => { t = !t; });}",
              "fn f(x: shared i32){x.edit(t => { if t < 5 {t += 2;} });}",
              "fn f(x: shared i32){return x.read(n => f(n));}",
              "fn f(x: shared i32){x.edit(t => { bad(); });}",
              "fn f(x: shared i32){return x.read(t => other);}",
              "fn f(){let x = shared 1+2;}", "fn f(){let x = shared 1;let x = shared 2;}",
              "fn f(var a: shared i32){}", "fn f(){let a:shared str=shared 1;}",
              "fn f(){for x in data {continue;}}", "fn f(){for (x,y) in pairs() {break;}}"]
    for directory in ("examples", "performance"):
        for path in sorted((REFERENCE / directory).rglob("*.cl")):
            yield b"PM" + request(1, str(path.relative_to(REFERENCE)).encode(), path.read_bytes())[2:]
    for path in sorted((HERE / "clust").glob("*.cl")):
        yield b"PM" + request(2, path.name.encode(), path.read_bytes())[2:]
    for path in sorted((REFERENCE / "stdlib").glob("*.cl")):
        yield b"PI" + request(3, path.name.encode(), path.read_bytes())[2:]
    for path in (REFERENCE / "compiler/frontend/src/intrinsic.cl",
                 REFERENCE / "compiler/frontend/src/storage.cl", ROOT / "stdlib/char.cl"):
        yield b"PI" + request(3, path.name.encode(), path.read_bytes())[2:]
    cases += ["fn f(){return T {x:1,y};}", "fn f(){return a.B<C> {x:1,};}",
              "fn f(){if a && !b {v();} while x < y {break;}}",
              "fn f(){let x=shared {a:1,b:2}; x.edit(v=>{v.a+=v.b;}); return x.read(v=>v.a);}",
              "fn f(){let x=shared {a:{b:1},c:{b:true}};return x.read(v=>v.c.b);}",
              "fn f(x:shared {a:i32,b:{c:bool}}){x.edit(v=>{v.b.c=false;});return x.read(v=>v.a);}",
              "fn f(){let x=shared {a:1,b:true};g(x);return x.read(v=>v.b);}",
              "fn f(){let x=shared {a:1,a:2};}", "fn f(){let x=shared {a:1};return x.read(v=>v);}",
              "fn f(){let x=shared {a:1};return x.read(v=>v.b);}",
              "fn f(x:shared {a:i32,a:i32}){}", "fn f(){let x=shared {a:1+2};}"]
    for typ in ("var (i32) => i32", "(var (T) => U, T) => U", "(var *T,usize)",
                "var () => async", "() => async {u8; 4}", "var (x) ", "var (T)\n => U"):
        cases.append("enum E { X(" + typ + ") }")
    for typ in ("(var *T,usize)", "(*T, var *U)", "(var *T)", "(var *T,)",
                "(var *T, var U) => *T", "(var *var *T, { *U; 2 })", "(var *T, var U)"):
        data = request(5, b"pointer.cl", f"enum E {{ X({typ}) }}".encode())
        for magic in (b"PM", b"PI"):
            yield magic + data[2:]
    for depth in range(4):
        for scope in ("", "pub", "pub(crate)", "pub(self)", "pub(super)",
                      "pub(in super.super)", "pub(in super.super.super)",
                      "pub(in crate.a)", "pub(in crate.a.b)", "pub(in crate.b)",
                      "pub(in self.a)", "pub(in super.b)", "pub(in super.super.a)"):
            outer = "".join(f"mod {name} {{" for name in "abc"[:depth])
            text = outer + scope + " fn value() {} mod sibling {}" + "}" * depth
            yield b"PV" + request(6, b"visibility.cl", text.encode())[2:]
    from native import snippets
    for case in snippets():
        yield b"PM" + request(0, b"test.cl", case.encode())[2:]
    for case in cases:
        yield b"PM" + request(4, b"modules.cl", case.encode())[2:]


def source_check(lexer=False, modules=False):
    """Compare complete phase records with the frozen frontend."""
    destination = OUT / ("module-check" if modules else "lexer-check" if lexer else "source-check")
    destination.mkdir(exist_ok=True)
    source = HERE / "clust/main.cl"
    report = {"base": BASE, "host_sha256": sha(HOST), "oracle_sha256": sha(ORACLE),
              "sources": describe(ROOT, [str(p.relative_to(ROOT))
                                          for p in (HERE / "clust").glob("*.cl")]),
              "modes": {}, "cases": []}
    if modules:
        import bundle
        import projects
        assert (HERE / "clust/bundle.cl").read_text() == bundle.generate(), "run bundle.py"
        report["project_oracle_sha256"] = sha(PROJECT_ORACLE)
        report["project_frames"] = report["resolved"] = report["rejected"] = 0
        report["preparation"] = collections.Counter()
    def build_mode(mode):
        binary = destination / (mode + "-program")
        for step in ("syntax", "check", "emit-llvm", "build"):
            args = [HOST, step, source, "--release", "--overflow-checks=on"]
            if step == "build":
                binary.unlink(missing_ok=True)
                args += ["-o", binary]
            result = run(args, cwd=ROOT, mode=mode, timeout=420)
            (destination / f"{mode}-{step}.stdout").write_bytes(result.stdout)
            (destination / f"{mode}-{step}.stderr").write_bytes(result.stderr)
            assert result.returncode == 0, (mode, step, result.stderr)
        return binary, {"binary_sha256": sha(binary),
                        "ir_sha256": sha(destination / f"{mode}-emit-llvm.stdout")}

    # Each mode has distinct output files. Preserve deterministic case order
    # and keep the much larger compiler-source comparisons sequential.
    modes = ("off", "optimize")
    binaries = {}
    with ThreadPoolExecutor(max_workers=2) as workers:
        for mode, (binary, hashes) in zip(modes, workers.map(build_mode, modes)):
            report["modes"][mode] = hashes
            binaries[mode] = binary
    valid = invalid = 0
    inputs = module_cases() if modules else lexer_cases() if lexer else source_cases()
    if modules:
        compiler_inputs = dict(projects.compiler_cases())
        write_cases = projects.write_expectations()
        report["write_cases"] = dict(expected=len(write_cases), published=0, refused=0, exhausted=0, safe=0)
        feedback_cases = projects.feedback_expectations()
        report["feedback_cases"] = dict(expected=len(feedback_cases), published=0, safe=0, refused=0,
                                        diagnostics=collections.Counter())
        report["compiler_write_feedback"] = {}
        report["compiler_signatures"] = {}
        report["compiler_bodies"] = {}
        phases = {b"PK01": "construction", b"PL01": "closures", b"PH01": "application",
                  b"PT01": "inner", b"PD01": "defaults", b"PB01": "bases",
                  b"PQ01": "declarations", b"PG01": "signatures", b"PY01": "bodies",
                  b"PF02": "write_feedback", **projects.FLOW}
        for phase in projects.FLOW.values():
            report["compiler_" + phase] = {}
        inputs = itertools.chain(inputs, projects.cases(REFERENCE), projects.invalid(),
                                 projects.construction_cases(), projects.closure_cases(REFERENCE),
                                 projects.application_cases(REFERENCE), projects.inner_cases(REFERENCE),
                                 projects.default_cases(REFERENCE), projects.base_cases(REFERENCE),
                                 projects.declaration_cases(REFERENCE), projects.signature_cases(REFERENCE),
                                 projects.body_cases(), projects.flow_cases(), projects.feedback_cases(),
                                 compiler_inputs)
    def execute_case(data):
        project = modules and data.startswith(b"PJ01")
        preparation = modules and data[:4] in phases
        oracle = PROJECT_ORACLE if project or preparation else ORACLE
        timeout = 300 if modules and data.startswith(b"PF02") and data in compiler_inputs else 120
        expected = run([oracle] if lexer or modules else [oracle, "--source"], data=data, timeout=timeout)
        actual = {mode: run([binary], data=data, mode=mode) for mode, binary in binaries.items()}
        return data, project, preparation, expected, actual

    def comparisons():
        # Bound outstanding binary outputs as well as worker count. Never
        # run two whole-compiler graphs concurrently. Consume in case order
        # so the first reported difference and the receipt stay reproducible.
        pending = collections.deque()
        with ThreadPoolExecutor(max_workers=4) as workers:
            for data in inputs:
                if len(data) >= 65536 or (modules and data in compiler_inputs):
                    while pending:
                        yield pending.popleft().result()
                    yield execute_case(data)
                else:
                    pending.append(workers.submit(execute_case, data))
                    if len(pending) == 8:
                        yield pending.popleft().result()
            while pending:
                yield pending.popleft().result()

    for index, (data, project, preparation, expected, results) in enumerate(comparisons()):
        if preparation:
            assert expected.returncode == 0, (index, data[:36], expected.stderr)
            phase = phases[data[:4]]
            tree = records(expected.stdout)
            diagnostics = [p[32:37].decode() for tag, p in tree if tag == 3]
            if any(t == 48 for t, _ in tree):
                diagnostics.append("E0395")
            if any(t == 51 for t, _ in tree):
                diagnostics.append("E0396")
            report["preparation"][phase + "-" + next(iter(diagnostics), "success")] += 1
            if data in feedback_cases:
                outcome = feedback_cases[data]
                checks = report["feedback_cases"]
                if isinstance(outcome, list):
                    assert diagnostics == outcome and not any(t == 50 for t, _ in tree), (index, diagnostics, outcome)
                    checks["refused"] += 1
                    checks["diagnostics"].update(diagnostics)
                else:
                    assert not diagnostics and any(t == 40 for t, _ in tree), (index, diagnostics)
                    assert sum(t == 50 for t, _ in tree) == outcome, (index, outcome)
                    checks["safe"] += 1
                    checks["published"] += outcome
            if data in write_cases:
                count = write_cases[data]
                if count == -2:
                    assert diagnostics == ["E0395"] and any(
                        t == 48 and b"result contracts did not converge" in p for t, p in tree)
                    report["write_cases"]["exhausted"] += 1
                elif count == -1:
                    assert diagnostics == ["E0396"] and any(
                        t == 51 and b"mutable parameter storage contains a borrow" in p for t, p in tree)
                    report["write_cases"]["refused"] += 1
                else:
                    assert not diagnostics and sum(t == 50 for t, _ in tree) == count, (index, diagnostics, count)
                    report["write_cases"]["safe"] += 1
                    report["write_cases"]["published"] += count
            if data in compiler_inputs:
                entry = compiler_inputs[data]
                summary = {"case": index, "sources": sum(t == 20 for t, _ in tree)}
                assert not diagnostics, (entry, diagnostics)
                if data.startswith(b"PG01"):
                    summary["entries"] = sum(t == 22 for t, _ in tree)
                    summary["parameters_and_results"] = sum(t == 23 for t, _ in tree)
                    assert summary["entries"] > 0
                    report["compiler_signatures"][entry] = summary
                elif phase == "bodies":
                    summary["nodes"] = sum(t == 24 for t, _ in tree)
                    summary["functions"] = sum(t == 24 and p[0] == 1 for t, p in tree)
                    assert summary["nodes"] > summary["functions"] > 0
                    report["compiler_bodies"][entry] = summary
                elif phase == "write_feedback":
                    # Contract feedback can change the set and order of
                    # destructor instantiations. Compare the exact record
                    # stream with the integrated reference for this graph.
                    counts = collections.Counter(t for t, _ in tree)
                    assert counts[40] > 0
                    summary.update(functions=counts[40], dependencies=counts[50])
                    report["compiler_write_feedback"][entry] = summary
                elif phase in ("live", "initialization", "result_views", "result_storage", "storage_writes", "propagated_writes"):
                    counts = collections.Counter(t for t, _ in tree)
                    mir = report["compiler_mir"][entry]
                    assert counts[40] == mir["functions"]
                    summary.update(functions=counts[40])
                    if phase == "live":
                        assert counts[45] == mir["blocks"]
                        summary.update(blocks=counts[45])
                    elif phase == "result_views":
                        assert counts[47] == mir["functions"]
                        summary.update(readonly=sum(t == 47 and p[0] == 1 for t, p in tree),
                                       mutable=sum(t == 47 and p[0] == 2 for t, p in tree))
                    elif phase == "result_storage":
                        summary.update(dependencies=counts[49])
                    elif phase in ("storage_writes", "propagated_writes"):
                        summary.update(dependencies=counts[50])
                    else:
                        summary.update(provisional_reads_before_initialization=counts[46])
                    report["compiler_" + phase][entry] = summary
                else:
                    counts = collections.Counter(t for t, _ in tree)
                    summary.update(functions=counts[40], scopes=counts[41], locals=counts[42],
                                   blocks=counts[43], effects=counts[44])
                    assert counts[40] > 0 and counts[43] >= 3*counts[40]
                    if phase == "mir":
                        assert counts[44] == counts[40]
                        summary["unreachable"] = sum(t == 43 and p[24] == 0 for t, p in tree)
                        summary["calls"] = sum((len(p)-1)//8 for t, p in tree if t == 44)
                    report["compiler_"+phase][entry] = summary
            del tree
        if project and expected.returncode == 0:
            rejected = any(tag == 3 for tag, _ in records(expected.stdout))
            report["project_frames"] += 1
            report["rejected" if rejected else "resolved"] += 1
        assert expected.returncode in (0, 2)
        valid += expected.returncode == 0
        invalid += expected.returncode == 2
        row = {"input_sha256": digest(data), "status": expected.returncode,
               "stdout_sha256": digest(expected.stdout), "stderr_sha256": digest(expected.stderr)}
        for mode, actual in results.items():
            try:
                assert (actual.returncode, actual.stderr) == (expected.returncode, expected.stderr)
                if expected.returncode == 0:
                    compare(expected.stdout, actual.stdout)
                assert expected.stdout == actual.stdout
            except (AssertionError, ValueError):
                (destination / "failure.pc01").write_bytes(data)
                for label, result in [("expected", expected), ("actual", actual)]:
                    (destination / (label + ".stdout")).write_bytes(result.stdout)
                    (destination / (label + ".stderr")).write_bytes(result.stderr)
                save_json(destination / "failure.json", {"case": index, "mode": mode,
                          "expected_status": expected.returncode, "actual_status": actual.returncode})
                raise
        report["cases"].append(row)
    assert report["host_sha256"] == sha(HOST), "host changed during comparison"
    assert report["oracle_sha256"] == sha(ORACLE), "frontend oracle changed during comparison"
    if modules:
        checks = report["feedback_cases"]
        assert checks["expected"] == checks["safe"] + checks["refused"]
        coverage = report["write_cases"]
        assert coverage["expected"] == coverage["safe"] + coverage["refused"] + coverage["exhausted"]
        assert report["project_oracle_sha256"] == sha(PROJECT_ORACLE), "project oracle changed during comparison"
        assert report["sources"] == describe(ROOT, [str(p.relative_to(ROOT))
                                          for p in (HERE / "clust").glob("*.cl")]), "port changed during comparison"
    report.update(valid=valid, invalid=invalid)
    save_json(destination / "report.json", report)
    print(f"{destination.name} records match Rust for {valid} valid and {invalid} invalid inputs in both modes")


def probe(name, frozen=False):
    """Compile one capability probe in both modes with no Rust fallback."""
    if name not in ("cursor", "recursive-tree", "byte-buffer", "scalars", "owned-tokens", "owned-text", "immutable-tokens", "immutable-text"):
        raise ValueError(f"unknown probe: {name}")
    source = HERE / "fixtures" / (name + ".cl")
    if name == "cursor":
        source = HERE / "clust/cursor_test.cl"
    compiler = BIN if frozen else HOST
    destination = OUT / ("probes" if frozen else "host-probes") / name
    destination.mkdir(parents=True, exist_ok=True)
    inputs = [(b"", b"")]
    if name == "byte-buffer":
        inputs = [(b"", b"0\n1\n"), (b"word\r\n@", b"7\n2\n"),
                  ("é\r\nλ\r\n".encode(), b"8\n3\n"), (b"a\r\nb\rc\n", b"7\n4\n")]
    report = {"source": str(source.relative_to(ROOT)), "sha256": sha(source),
              "base": BASE, "reference_sha256": sha(BIN), "binary_sha256": sha(compiler),
              "runtime_sha256": sha(compiler.with_name(RUNTIME.name)), "modes": {}}
    success = True
    for mode in ("off", "optimize"):
        row = report["modes"][mode] = {}
        for step in ("syntax", "check", "emit-llvm", "build"):
            args = [compiler, step, source, "--release", "--overflow-checks=on"]
            binary = destination / (mode + "-program")
            if step == "build":
                with tempfile.TemporaryDirectory(dir=destination) as tmp:
                    built = Path(tmp) / "program"
                    args += ["-o", built]
                    result = run(args, mode=mode)
                    if result.returncode == 0:
                        if not built.is_file():
                            raise RuntimeError("native build did not produce an executable")
                        shutil.copy2(built, binary)
            else:
                result = run(args, mode=mode)
            (destination / f"{mode}-{step}.stdout").write_bytes(result.stdout)
            (destination / f"{mode}-{step}.stderr").write_bytes(result.stderr)
            row[step] = {"status": result.returncode, "args": [str(x) for x in args],
                         "stdout_sha256": digest(result.stdout), "stderr": result.stderr.decode(errors="replace")}
            print(f"{name} {mode} {step}: {result.returncode} {result.stderr.decode(errors='replace').strip()}")
            if result.returncode != 0:
                success = False
                break
        if row.get("build", {}).get("status") == 0:
            row["run"] = []
            for index, (data, expected) in enumerate(inputs):
                result = run([binary], data=data, mode=mode)
                (destination / f"{mode}-run-{index}.stdout").write_bytes(result.stdout)
                (destination / f"{mode}-run-{index}.stderr").write_bytes(result.stderr)
                passed = (result.returncode, result.stdout, result.stderr) == (0, expected, b"")
                row["run"].append({"input_hex": data.hex(), "expected_hex": expected.hex(),
                                   "actual_hex": result.stdout.hex(), "status": result.returncode,
                                   "stderr": result.stderr.decode(errors="replace"), "pass": passed})
                success &= passed
    report["pass"] = success
    save_json(destination / "report.json", report)
    if not success:
        raise SystemExit(1)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["prepare", "selftest", "inventory", "host-check", "oracle-test", "source-check", "lexer-check", "module-check", "assembled", "native-smoke", "snapshot", "probe"])
    parser.add_argument("name", nargs="?")
    parser.add_argument("--frozen", action="store_true", help="probe the original C0 compiler")
    args = parser.parse_args()
    if args.frozen and args.command != "probe":
        parser.error("--frozen requires probe")
    OUT.mkdir(parents=True, exist_ok=True)
    if args.command == "snapshot":
        if not args.name or not args.name.replace("-", "").isalnum():
            parser.error("snapshot requires a simple unique name")
        snapshot(args.name)
    elif args.command == "probe":
        probe(args.name, args.frozen)
    else:
        {"prepare": prepare, "selftest": selftest, "inventory": inventory, "host-check": host_check,
         "oracle-test": oracle_test, "source-check": source_check, "lexer-check": lambda: source_check(True), "module-check": lambda: source_check(modules=True),
         "assembled": assembled, "native-smoke": native_smoke}[args.command]()


if __name__ == "__main__":
    main()
