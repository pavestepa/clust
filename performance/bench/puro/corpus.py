"""Check compiler coverage and baseline stability on the existing corpus."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import subprocess as sp
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "logquery"))
from measure import CLUST, ENV, ROOT, digest


def compile_module(compiler, source, mode, checks, explain=False):
    cmd = [compiler, "emit-llvm", source, "--release", f"--overflow-checks={checks}"]
    env = dict(ENV)
    if explain:
        env["CLUST_PURO_EXPLAIN"] = "1"
    if mode is None:
        env.pop("CLUST_PURO", None)
    else:
        env["CLUST_PURO"] = mode
    p = sp.run(cmd, env=env, capture_output=True, timeout=60, cwd=ROOT)
    if p.returncode < 0 or b"panicked at" in p.stderr:
        raise RuntimeError((source, mode, p.stderr[-300:]))
    if not p.returncode and (b"emission fallback" in p.stderr or b"rejected physical" in p.stderr):
        raise RuntimeError((source, mode, "Rejected optimization"))
    return p


def emit(compiler, source, mode):
    p = compile_module(compiler, source, mode, "on", explain=True)
    if p.returncode:
        # Keep the native backend diagnostic distinct from per-mode plan traces.
        return dict(status=p.returncode, diagnostic=p.stderr.decode().strip().splitlines()[-1])
    return dict(status=0, sha256=sha256(p.stdout).hexdigest())


def compare_default(reference, paths, output):
    records = {}
    report = dict(reference_puro=digest(reference), compiler=digest(CLUST), programs=records)
    for source in paths:
        name = str(source.relative_to(ROOT))
        item = records[name] = dict(source=digest(source))
        for checks in ("on", "off"):
            before = compile_module(reference, name, "optimize", checks)
            now = compile_module(CLUST, name, None, checks)
            if (before.returncode, before.stdout, before.stderr) != (
                now.returncode, now.stdout, now.stderr
            ):
                raise ValueError(f"Default differs from explicit PURO for {name}, checks={checks}")
            item[checks] = dict(status=now.returncode, stdout=sha256(now.stdout).hexdigest(),
                                stderr=sha256(now.stderr).hexdigest())
    output.write_text(json.dumps(report, indent=2) + "\n")
    for checks in ("on", "off"):
        emitted = sum(item[checks]["status"] == 0 for item in records.values())
        print(f"Overflow checks {checks}: {emitted} identical modules, "
              f"{len(paths) - emitted} identical diagnostics")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--before", type=Path)
    parser.add_argument("--debug", action="store_true")
    parser.add_argument("--reference-puro", type=Path,
                        help="Also compare default emission with this binary in optimize mode")
    args = parser.parse_args()
    debug = ROOT / "target/debug/clust"
    work = ROOT / "target/parity"
    work.mkdir(parents=True, exist_ok=True)
    records = {}
    report = dict(compiler=digest(CLUST), programs=records)
    if args.before:
        report["before"] = digest(args.before)
    if args.debug:
        report["debug"] = digest(debug)
    paths = sorted(ROOT.glob("examples/**/main.cl")) + sorted(ROOT.glob("performance/bench/**/*.cl"))
    paths += sorted(ROOT.glob("performance/logquery/*.cl"))
    paths += sorted(ROOT.glob("performance/parity/*.cl"))
    paths.append(ROOT / "performance/todo/clust/main.cl")
    if args.reference_puro:
        compare_default(args.reference_puro.resolve(), paths, work / "default-emission.json")
    for source in paths:
        name = str(source.relative_to(ROOT))
        item = records[name] = dict(source=digest(source))
        item["off"] = emit(CLUST, source, "off")
        item["puro"] = emit(CLUST, source, None)
        if item["puro"] != emit(CLUST, source, "optimize"):
            raise ValueError(f"Default and explicit PURO disagree for {name}")
        if item["puro"]["status"] != item["off"]["status"]:
            raise ValueError(f"Different compilation outcome for {name}")
        if args.before:
            item["before"] = emit(args.before.resolve(), source, "off")
            if item["before"]["status"] != item["off"]["status"]:
                raise ValueError(f"Baseline coverage changed for {name}")
        if args.debug:
            item["debug"] = emit(debug, source, None)
            if item["debug"] != item["puro"]:
                raise ValueError(f"Debug and release compiler disagree for {name}")
        if item["off"]["status"]:
            print("No native module", name, item["off"]["diagnostic"], flush=True)
        if args.before and item["before"] != item["off"]:
            print("Baseline bytes changed", name, flush=True)
    (work / "corpus.json").write_text(json.dumps(report, indent=2) + "\n")
    print("Programs checked", len(paths))


if __name__ == "__main__":
    main()
