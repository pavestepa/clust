"""Compare every target mode to R and every native generation to C-on."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import difflib
import json
from pathlib import Path
import subprocess
import tempfile

import lab
import c6_compare
import c8_bootstrap

STAGES = ("C-on", "C-off", "S2", "S3")
MODES = ("off", "analyze", "optimize", "default")


def emit(binary, path, mode, flag, explain):
    env = lab.env(mode)
    if mode == "default":
        env.pop("CLUST_PURO")
    if explain:
        env["CLUST_PURO_EXPLAIN"] = "1"
    result = subprocess.run([binary, "emit-llvm", path, "--release", "--overflow-checks=" + flag],
                            capture_output=True, env=env, cwd=lab.REFERENCE, timeout=600)
    return result.returncode, result.stdout, result.stderr


def preserve(folder, a, b):
    folder.mkdir(parents=True, exist_ok=True)
    for name, left, right in zip(("status", "llvm", "stderr"), a, b):
        if left == right:
            continue
        if name == "status":
            left, right = str(left).encode(), str(right).encode()
        (folder / (name + ".expected")).write_bytes(left)
        (folder / (name + ".actual")).write_bytes(right)
        diff = difflib.diff_bytes(difflib.unified_diff, left.splitlines(True),
                                  right.splitlines(True), b"expected", b"actual", n=1)
        (folder / (name + ".diff")).write_bytes(b"".join(diff))


def compare(work=c8_bootstrap.WORK):
    build = c8_bootstrap.verified(work)
    cases = list(c6_compare.sources())
    out = Path(tempfile.mkdtemp(dir=work, prefix="corpus-"))
    binaries = {name: work / name / "driver" for name in STAGES}
    hashes = {k: lab.sha(path) for k, path in binaries.items()}

    def run(pair):
        key, path, _ = pair
        results = {}
        assembled = {}
        for flag in ("on", "off"):
            rows = {}
            for mode in MODES:
                plain = emit(lab.HOST, path, mode, flag, False)
                diagnostic = emit(lab.HOST, path, mode, flag, True)
                assert plain[:2] == diagnostic[:2]
                expected = plain + (diagnostic[2],)
                native = {}
                for stage, binary in binaries.items():
                    a = emit(binary, path, mode, flag, False)
                    b = emit(binary, path, mode, flag, True)
                    assert a[:2] == b[:2], (stage, key, mode, flag, "explain changed output")
                    observed = a + (b[2],)
                    if expected != observed:
                        preserve(out / key / flag / mode / stage / "plain", plain, a)
                        preserve(out / key / flag / mode / stage / "explain", diagnostic, b)
                    native[stage] = observed
                    if a[0] == 0:
                        digest = lab.digest(a[1])
                        if digest not in assembled:
                            obj = out / key / (digest + ".o")
                            obj.parent.mkdir(parents=True, exist_ok=True)
                            clang = lab.run(["clang", "-x", "ir", "-c", "-o", obj, "-"], data=a[1])
                            if clang.returncode != 0:
                                obj.with_suffix(".ll").write_bytes(a[1])
                                obj.with_suffix(".err").write_bytes(clang.stderr)
                            assert a[1] and clang.returncode == 0, (key, clang.stderr[:500])
                            assembled[digest] = lab.sha(obj)
                first = native["C-on"]
                assert all(value == first for value in native.values()), (key, flag, mode, out)
                if mode == "analyze":
                    assert rows["off"]["ir"] == lab.digest(first[1])
                if mode == "default":
                    assert prior == (expected, first), (key, flag, "unexpected default")
                prior = expected, first
                rows[mode] = dict(ir=lab.digest(first[1]), status=first[0], stderr=lab.digest(first[2]),
                                  explanation=lab.digest(first[3]), reference_ir=lab.digest(expected[1]),
                                  matched=expected[:3] == first[:3], explain=expected[3] == first[3])
            results[flag] = rows
        return key, dict(source=lab.sha(path), observations=results, objects=assembled)

    with ThreadPoolExecutor(max_workers=5) as pool:
        inventory = dict(pool.map(run, cases))
    summary = dict(drivers=hashes, host=build["host"], corpus=len(cases), directory=str(out),
                   comparisons_per_stage=len(cases)*len(MODES)*4, results={})
    for flag in ("on", "off"):
        for mode in MODES:
            observations = {k: v["observations"][flag][mode] for k, v in inventory.items()}
            summary["results"][flag + "-" + mode] = dict(
                ir_differences=[k for k, v in observations.items() if not v["matched"]],
                explanation_differences=[k for k, v in observations.items() if not v["explain"]],
                accepted=sum(v["status"] == 0 for v in observations.values()))
    lab.save_json(out / "inventory.json", inventory)
    summary["inventory"] = lab.sha(out / "inventory.json")
    summary["distinct_modules_assembled"] = sum(len(v["objects"]) for v in inventory.values())
    summary["stages_agree"] = True
    summary["reference_agrees"] = all(not v["ir_differences"] and not v["explanation_differences"]
                                      for v in summary["results"].values())
    assert len(inventory) == len(cases) == 109
    assert c8_bootstrap.verified(work) == build
    lab.save_json(work / "corpus.json", summary)
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work", type=Path, default=c8_bootstrap.WORK)
    result = compare(parser.parse_args().work.resolve())
    print(json.dumps(result, indent=2))
    if not result["reference_agrees"]:
        raise SystemExit(1)
