"""Differential checks for Clust's native off-mode emitter. Run after C5 host-check."""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import difflib
import json
from pathlib import Path
import tempfile

import lab

DEST = lab.OUT / "baseline"
FLAGS = ["--release", "--overflow-checks=on"]
MODES = ("off", "optimize")
DRIVERS = lab.OUT / "baseline-driver"


def fingerprint():
    files = [*sorted((lab.HERE / "clust").glob("*.cl")), lab.HERE / "io.c"]
    return {str(p.relative_to(lab.HERE)): lab.sha(p) for p in files}


def build(mode):
    # Compile precisely the module whose digest is recorded. Do not let a
    # failed native emission silently send the driver through another backend.
    source = lab.HERE / "clust/driver.cl"
    emitted = lab.run([lab.HOST, "emit-llvm", source, *FLAGS], mode=mode, timeout=600)
    assert emitted.returncode == 0 and emitted.stdout, emitted.stderr[:2048]
    print(mode, "emitted", len(emitted.stdout), "bytes", flush=True)
    with tempfile.TemporaryDirectory(dir=DRIVERS) as name:
        obj = Path(name) / "driver.o"
        binary = Path(name) / "driver"
        clang = lab.run(["clang", "-x", "ir", "-O3", "-c", "-", "-o", obj],
                        data=emitted.stdout, timeout=900)
        assert clang.returncode == 0, clang.stderr[:2048]
        link = lab.run(["clang", "-O2", "-Wall", "-Wextra", "-Werror",
                        lab.HERE / "io.c", obj, "-o", binary])
        assert link.returncode == 0, link.stderr[:2048]
        record = dict(ir=lab.digest(emitted.stdout), object=lab.sha(obj), binary=lab.sha(binary))
        obj.replace(DRIVERS / (mode + ".o"))
        binary.replace(DRIVERS / mode)
    print(mode, "linked", record["binary"], flush=True)
    return record


def build_drivers(reuse=False):
    DRIVERS.mkdir(parents=True, exist_ok=True)
    receipt = DRIVERS / "build.json"
    files = fingerprint()
    runtime = lab.sha(lab.RUNTIME)
    assert runtime == lab.sha(lab.HOST.with_name(lab.RUNTIME.name))
    if not reuse:
        with ThreadPoolExecutor(max_workers=2) as pool:
            builds = dict(zip(MODES, pool.map(build, MODES)))
        assert files == fingerprint()
        lab.save_json(receipt, dict(host=lab.sha(lab.HOST), runtime=runtime, sources=files,
                                    flags=FLAGS, modes=builds))
    record = json.loads(receipt.read_text())
    assert record["host"] == lab.sha(lab.HOST) and record["sources"] == files
    assert record["runtime"] == runtime and record["flags"] == FLAGS
    drivers = {mode: DRIVERS / mode for mode in MODES}
    for mode, binary in drivers.items():
        assert record["modes"][mode]["binary"] == lab.sha(binary)
    return drivers


def invoke(binary, source, flags=FLAGS):
    return lab.run([binary, "emit-llvm", source, *flags], mode="off", timeout=420)


def store_observation(folder, name, result):
    folder.mkdir(parents=True, exist_ok=True)
    (folder / (name + ".stdout")).write_bytes(result.stdout)
    (folder / (name + ".stderr")).write_bytes(result.stderr)
    return dict(status=result.returncode, stdout=lab.digest(result.stdout),
                stderr=lab.digest(result.stderr))


def sources():
    inventory = json.loads((lab.OUT / "host-inventory.json").read_text())
    assert inventory["binary_sha256"] == lab.sha(lab.HOST)
    assert inventory["base"] == lab.BASE and len(inventory["entries"]) == 107
    for entry in inventory["entries"]:
        path = lab.REFERENCE / entry["path"]
        assert lab.sha(path) == entry["sha256"]
        yield entry["path"], path, entry["results"]["emit-llvm-off"]["status"]
    joined = lab.OUT / "assembled"
    manifest = json.loads((joined / "manifest.json").read_text())
    for name in ("postgres", "native-http"):
        path = joined / (name + ".cl")
        assert lab.sha(path) == manifest[name]["input_sha256"]
        yield "assembled/" + path.name, path, 0


def compare(driver, key, path, expected, folder, flags):
    actual = invoke(driver, path, flags)
    result = store_observation(folder, driver.name, actual)
    matches = (expected.returncode, expected.stdout, expected.stderr) == (
        actual.returncode, actual.stdout, actual.stderr)
    result["matched"] = matches
    if not matches:
        stream = "stdout" if expected.stdout != actual.stdout else "stderr"
        a = getattr(expected, stream).decode(errors="replace").splitlines(True)
        b = getattr(actual, stream).decode(errors="replace").splitlines(True)
        delta = difflib.unified_diff(a, b, "rust/" + key, driver.name + "/" + key)
        (folder / (driver.name + ".diff")).write_text("".join(delta))
    if actual.returncode == 0:
        obj = folder / (driver.name + ".o")
        assembled = lab.run(["clang", "-x", "ir", "-c", "-o", obj, "-"], data=actual.stdout)
        result["assembler"] = store_observation(folder, driver.name + ".clang", assembled)
        if not actual.stdout or assembled.returncode or not obj.is_file():
            result["matched"] = False
        else:
            result["object"] = lab.sha(obj)
    return result


def compare_all(drivers, checked=True):
    flags = ["--release", "--overflow-checks=" + ("on" if checked else "off")]
    assert set(drivers) == set(MODES)
    assert all(binary.is_file() for binary in drivers.values())
    assert all(binary.resolve() not in (lab.HOST.resolve(), lab.BIN.resolve())
               for binary in drivers.values())
    DEST.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix="comparison-", dir=DEST))
    hashes = {mode: lab.sha(path) for mode, path in drivers.items()}

    def check(case):
        key, path, status = case
        folder = output / key
        expected = invoke(lab.HOST, path, flags)
        ref = store_observation(folder, "rust", expected)
        assert expected.returncode == status and status in (0, 1), key
        assert bool(expected.stdout) == (status == 0), key
        results = {mode: compare(binary, key, path, expected, folder, flags)
                   for mode, binary in drivers.items()}
        if status == 0 and results["off"].get("object") != results["optimize"].get("object"):
            for record in results.values():
                record["matched"] = False
        return dict(path=key, source=lab.sha(path), rust=ref, modes=results)

    with ThreadPoolExecutor(max_workers=4) as pool:
        cases = list(pool.map(check, sources()))
    assert hashes == {mode: lab.sha(path) for mode, path in drivers.items()}
    counts = Counter(row["rust"]["status"] for row in cases)
    failures = [(row["path"], mode) for row in cases for mode in MODES
                if not row["modes"][mode]["matched"]]
    report = dict(base=lab.BASE, host=lab.sha(lab.HOST), drivers=hashes,
                  target="off", flags=flags, cases=cases, failures=failures,
                  emitted=counts[0], refused=counts[1])
    lab.save_json(output / "report.json", report)
    print(output, counts, len(failures), "differences")
    assert counts == {0: 101, 1: 8} and not failures, failures[:12]
    return output / "report.json"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reuse", action="store_true", help="reuse hash-verified C6 drivers")
    args = parser.parse_args()
    binaries = build_drivers(args.reuse)
    for checked in (True, False):
        report = compare_all(binaries, checked)
        name = "checked" if checked else "wrapping"
        lab.save_json(DEST / (name + ".json"), json.loads(report.read_text()))
