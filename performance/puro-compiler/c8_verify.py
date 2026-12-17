"""Check native generations, linked applications and negative proofs."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import itertools
import json
from pathlib import Path
import tempfile

import lab
import c6_compare
import c6_native
import c7_compare
import c7_regressions
import c8_applications
import c8_bootstrap
import c8_cli
import c8_interpreters


def host_delta(work):
    """Describe the two R emissions of the compiler, with no IR normalization."""
    differences = []
    total = 0
    with (work / "C-off/driver.ll").open("rb") as off, (work / "C-on/driver.ll").open("rb") as on:
        for line, (a, b) in enumerate(itertools.zip_longest(off, on, fillvalue=b""), 1):
            if a != b:
                total += 1
                if total <= 10:
                    differences.append(dict(line=line, off=a.decode(), optimize=b.decode()))
    return dict(differing_lines=total, samples=differences)


def graph_checks(work, binary, mode):
    path = work / "clust/validation_test.cl"
    emitted = lab.run([binary, "emit-llvm", path, *c6_compare.FLAGS], mode=mode, timeout=600)
    assert emitted.returncode == 0 and emitted.stdout and not emitted.stderr, emitted.stderr[:1000]
    with tempfile.TemporaryDirectory(dir=work) as folder:
        program = Path(folder) / "graph"
        clang = lab.run(["clang", "-O0", "-x", "ir", "-", "-o", program],
                        data=emitted.stdout, timeout=300)
        assert not clang.returncode, clang.stderr[:600]
        run = lab.run([program])
        assert c6_native.observed(run) == (0, b"", b""), (mode, run)
        return dict(total=194, previous=181, physical=13, source=lab.sha(path), mode=mode,
                    ir=lab.digest(emitted.stdout), program=lab.sha(program), status=run.returncode)


def stage_checks(work, name):
    """Can run as soon as the stage is built. Verify receipts again at collection."""
    binary = work / name / "driver"
    stage = json.loads((binary.parent / "receipt.json").read_text())
    assert stage["binary"] == lab.sha(binary)
    mode = "off" if name == "C-off" else "optimize"
    result = dict(stage=name, binary=stage["binary"], graphs=graph_checks(work, binary, mode))
    # All programs and project outputs live in disjoint temporary roots.
    with ThreadPoolExecutor(max_workers=2) as pool:
        native = {m: pool.submit(c6_native.test_driver, binary, m) for m in ("off", "optimize")}
        result["cli"] = c8_cli.compare(binary)
        result["applications"] = c8_applications.compare(binary)
        result["native"] = {m: task.result() for m, task in native.items()}
    assert stage["binary"] == lab.sha(binary)
    lab.save_json(binary.parent / "tests.json", result)
    print(name, "passed", result["graphs"]["total"], "graph checks,", len(result["cli"]),
          "CLI cases and", sum(v["total"] for v in result["native"].values()),
          "native cases plus applications", flush=True)
    return result


def verify(work, reuse=False):
    build = c8_bootstrap.verified(work)
    if not reuse:
        with ThreadPoolExecutor(max_workers=2) as pool:
            list(pool.map(lambda name: stage_checks(work, name), c7_compare.STAGES))
    report = {}
    stages = {}
    for name in c7_compare.STAGES:
        path = work / name / "tests.json"
        result = json.loads(path.read_text())
        assert result["stage"] == name and result["binary"] == build["stages"][name]["binary"]
        assert result["graphs"]["source"] == lab.sha(work / "clust/validation_test.cl")
        assert result["graphs"]["status"] == 0 and result["graphs"]["total"] == 194
        assert set(result["native"]) == {"off", "optimize"}
        assert all(r["total"] == 50 and r["binary"] == result["binary"] for r in result["native"].values())
        assert len(result["cli"]) == 60
        stages[name] = dict(binary=result["binary"], receipt=lab.sha(path),
                            graphs=result["graphs"], cli=len(result["cli"]),
                            native={k: v["total"] for k, v in result["native"].items()})
        # The generated test input uses a fresh temporary path per run.
        # Compare fault text and status after each raw differential check.
        apps = result["applications"]
        for item in apps["sums"].values():
            item.pop("ir")
        apps["guards"].pop("results")
        for item in apps["database"].values():
            item.pop("binary")
        for item in apps["todo"].values():
            item.pop("object")
        if report:
            assert report["cli"] == result["cli"] and report["applications"] == apps, name
        else:
            report = dict(cli=result["cli"], applications=apps)
    drivers = [work / name / "driver" for name in stages]
    with ThreadPoolExecutor(max_workers=2) as pool:
        interpreters = pool.submit(c8_interpreters.compare, drivers)
        report["regions"] = c7_regressions.compare(drivers)
        report["interpreters"] = interpreters.result()
    report["stages"] = stages
    report["reference_to_self"] = c8_bootstrap.check_point(work, "C-on", "S2")
    report["host_delta"] = host_delta(work)
    report["host"] = build["host"]
    report["runtime"] = build["runtime"]
    report["guard_modes"] = ["on-optimize", "off-optimize", "on-off", "off-off"]
    assert c8_bootstrap.verified(work) == build
    lab.save_json(work / "tests.json", report)
    print("All stages agree with the execution controls.", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work", type=Path, default=c8_bootstrap.WORK)
    parser.add_argument("--stage", choices=c7_compare.STAGES)
    parser.add_argument("--reuse", action="store_true")
    args = parser.parse_args()
    if args.stage:
        stage_checks(args.work.resolve(), args.stage)
    else:
        verify(args.work.resolve(), args.reuse)
