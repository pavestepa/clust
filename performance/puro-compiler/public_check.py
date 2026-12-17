"""Differential gate for the actual native check command, including rejected roots."""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import struct
import tempfile

import lab
import native
import projects
import standalone
import verify_evidence


def unpack(frame):
    """Read trusted test overlays only. Never materialize protocol fuzz inputs."""
    offset = 4

    def number():
        nonlocal offset
        value, = struct.unpack_from("<Q", frame, offset)
        offset += 8
        return value

    def string():
        nonlocal offset
        size = number()
        offset += size
        return frame[offset - size:offset]

    files = {}
    for _ in range(number()):
        name = string().decode()
        assert name not in files and not Path(name).is_absolute() and ".." not in Path(name).parts
        files[name] = string()
    assert offset == len(frame) and files
    return files


def inputs():
    # Keep the original syntax tests. Exercise old function declarations
    # a second time with the current result delimiter.
    seen = set()
    compiler = {data[4:] for data, _ in projects.compiler_cases()}
    for suite in (projects.feedback_cases(), projects.body_cases(),
                  projects.signature_cases(lab.REFERENCE), projects.declaration_cases(lab.REFERENCE),
                  projects.application_cases(lab.REFERENCE), projects.cases(lab.REFERENCE)):
        for frame in suite:
            if frame[4:] in compiler:
                continue  # Checked at the original paths in main().
            files = unpack(frame)
            key = projects.project(files)
            if key not in seen:
                seen.add(key)
                yield ("single" if len(files) == 1 else "package"), files
    for text in dict.fromkeys(s.replace("->", ":") for s in native.snippets() if "->" in s):
        yield "current_syntax", {"main.cl": text.encode()}
    for family, source, _ in verify_evidence.control_inputs():
        yield family, {"main.cl": source.encode()}


def compare(path, binaries, cwd=None, timeout=120):
    args = ["check", path]
    expected = lab.run([lab.HOST, *args], cwd=cwd or lab.REFERENCE, timeout=timeout)
    assert expected.returncode in (0, 1), (path, expected.stderr[:512])
    for mode, binary in binaries.items():
        actual = lab.run([binary, *args], mode=mode, cwd=cwd or lab.REFERENCE, timeout=timeout)
        assert standalone.observed(expected) == standalone.observed(actual), (
            mode, path, expected.returncode, actual.returncode,
            expected.stdout[:512], actual.stdout[:512], expected.stderr[:1024], actual.stderr[:1024])
    # Normalize temporary paths only after an exact byte comparison.
    root = str(cwd or lab.ROOT).encode()
    return dict(status=expected.returncode, stdout=lab.digest(expected.stdout),
                stderr=lab.digest(expected.stderr.replace(root, b"$ROOT")))


def overlay(case, binaries):
    family, files = case
    with tempfile.TemporaryDirectory(dir=lab.OUT) as directory:
        for name, body in files.items():
            dest = Path(directory) / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(body)
        try:
            result = compare(next(iter(files)), binaries, directory)
        except AssertionError as error:
            raise AssertionError((family, list(files), next(iter(files.values()))[:512], error)) from error
    return dict(family=family, input=lab.digest(projects.project(files)), **result)


def inventory(binaries):
    reference = json.loads((lab.OUT / "host-inventory.json").read_text())
    assert reference["base"] == lab.BASE and reference["binary_sha256"] == lab.sha(lab.HOST)
    for entry in reference["entries"]:
        path = lab.REFERENCE / entry["path"]
        assert lab.sha(path) == entry["sha256"]
        result = compare(path, binaries)
        assert result["status"] == entry["results"]["check-optimize"]["status"]
        yield dict(family="inventory", path=entry["path"], input=entry["sha256"], **result)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--baseline", action="store_true", help="check the C6 driver builds")
    source.add_argument("--bootstrap", type=Path, help="directory with the C8 native generations")
    args = parser.parse_args()
    if args.bootstrap:
        import c6_compare
        import c8_bootstrap
        work = args.bootstrap.resolve()
        stages = {"off": "C-off", "optimize": "C-on"}
        binaries = {mode: work / name / "driver" for mode, name in stages.items()}
        control = c8_bootstrap.reference()
        files = c6_compare.fingerprint()
        for name, digest in files.items():
            assert lab.sha(work / name) == digest
        modes = {k: json.loads((binary.parent / "receipt.json").read_text())
                 for k, binary in binaries.items()}
        for mode, record in modes.items():
            assert record["target"] == mode and record["stage"] == stages[mode]
            assert record["builder"] == lab.sha(lab.HOST)
        report = dict(host=lab.sha(lab.HOST), modes=modes)
        output = work / "public-check.json"
    elif args.baseline:
        import c6_compare
        binaries = c6_compare.build_drivers(reuse=True)
        report = json.loads((c6_compare.DRIVERS / "build.json").read_text())
        output = c6_compare.DEST / "public-check.json"
    else:
        report = json.loads((native.DEST / "report.json").read_text())
        binaries = {mode: native.DEST / mode for mode in standalone.MODES}
        output = lab.OUT / "public-check.json"
    assert report["host"] == lab.sha(lab.HOST)
    assert all(lab.sha(binary) == report["modes"][mode]["binary"] for mode, binary in binaries.items())
    paths = [str(p.relative_to(lab.ROOT)) for p in (lab.HERE / "clust").glob("*.cl")]
    sources = lab.describe(lab.ROOT, paths)
    with ThreadPoolExecutor(max_workers=4) as pool:
        cases = list(pool.map(lambda case: overlay(case, binaries), inputs()))
    cases.extend(inventory(binaries))
    for path in verify_evidence.assembled_inputs():
        result = compare(path, binaries)
        assert result["status"] == 0
        cases.append(dict(family="todo", input=lab.sha(path), path=path.name, **result))
    with tempfile.TemporaryDirectory(dir=lab.OUT) as directory:
        for name, content in (("absent.cl", None), ("bad.cl", b"\xff")):
            if content is not None:
                (Path(directory) / name).write_bytes(content)
            result = compare(name, binaries, directory)
            assert result["status"] == 1
            cases.append(dict(family="input", path=name, input=lab.digest(content or b""), **result))
    for name in ("validation_test.cl", "main.cl", "driver.cl"):
        path = lab.HERE / "clust" / name
        result = compare(path, binaries, timeout=360)
        assert result["status"] == 0
        cases.append(dict(family="compiler", input=lab.sha(path), path=name, **result))
    assert sources == lab.describe(lab.ROOT, paths)
    counts = Counter(case["family"] for case in cases)
    assert counts["inventory"] == 107 and counts["compiler"] == 3 and counts["input"] == 2
    assert counts["single"] >= 3626 and counts["package"] >= 10 and counts["current_syntax"] == 1056
    assert sum(counts[key] for key in ("pinned", "callback", "cleanup", "loop")) == 537
    # A compact deterministic receipt. Each digest includes input, outcome,
    # and both output streams. Retain individual rows for real file roots.
    groups = {}
    for family, count in sorted(counts.items()):
        group = [case for case in cases if case["family"] == family]
        groups[family] = dict(total=count, refused=sum(row["status"] for row in group),
                              sha256=hashlib.sha256(json.dumps(group, sort_keys=True).encode()).hexdigest())
    result = dict(base=lab.BASE, host=report["host"], modes=report["modes"],
                  sources=sources, groups=groups, total=len(cases), refused=sum(row["status"] for row in cases),
                  roots=[case for case in cases if "path" in case])
    if args.bootstrap:
        assert c8_bootstrap.reference() == control and c6_compare.fingerprint() == files
        assert all(lab.sha(binary) == modes[mode]["binary"] for mode, binary in binaries.items())
    lab.save_json(output, result)
    print(f'{len(cases)} complete check commands match Rust in both modes, {result["refused"]} rejected')


if __name__ == "__main__":
    main()
