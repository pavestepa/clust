"""Compare the object Todo application with the flat router and equal-thread P0 servers."""
import argparse
import os
import json
from pathlib import Path
import shutil
import subprocess as sp
import sys

HERE = Path(__file__).resolve().parent
TODO = HERE.parent
ROOT = TODO.parents[1]
OUT = ROOT / "target/todo-objects"
PORT = ROOT / "target/port"
NAMES = ("objects", "clust", "hyper", "arm64")


def point_source(host):
    text = (host / "server.cl").read_text()
    start = text.index("unsafe fn memory(")
    end = text.index("// Text parameters", start)
    # The standalone host builder stages one file. Keep the service identical
    # to the module used by the full application.
    return (text[:start] + (HERE / "domain.cl").read_text()
            + (HERE / "point.cl").read_text() + "\n" + text[end:])


def network(args):
    equal = args.p0 / "performance/todo/owner_study/equal"
    if not (equal / "check.py").is_file():
        raise SystemExit("Pass --p0 pointing to the equal-thread runtime checkout (c5dabd5).")
    sys.path.insert(0, str(equal))
    import check
    import build as lab
    from split import run
    from check_team import shared
    from clust_host.build import build_runtime
    import prepare
    if "CLUST_PURO_MODELS" in os.environ:
        lab.bench.ENV["CLUST_PURO_MODELS"] = os.environ["CLUST_PURO_MODELS"]
    base = args.controls
    if base:
        meta = json.loads((base / "equal-build.json").read_text())
        assert lab.bench.digest(lab.COMPILER) == meta["compiler"]
        for name, digest in meta["inputs"].items():
            assert lab.bench.digest(args.p0 / name) == digest
        for name in ("hyper", "arm64", "arm64-team", "split-client"):
            assert lab.bench.digest(base / name) == meta["files"][name]
            shutil.copy2(base / name, OUT / name)
        obj, = args.handler.glob("**/out/nativePuro.o")
        assert lab.bench.digest(obj) == meta["handler"]
    else:
        obj = prepare.rust(OUT, None)
        prepare.arm(OUT)
        lab.load_client(OUT / "clients", split=True)
        shutil.copy2(OUT / "clients/split-client", OUT / "split-client")
    assert (obj.parent / "record_limits.rs").read_text() == "(384, 0)"
    lab.ARCHIVE = OUT / "native.a"
    build_runtime.build(lab.COMPILER, lab.ARCHIVE)
    source = point_source(lab.HOST)
    lab.compile_server(OUT, obj, "clust")
    lab.compile_server(OUT, obj, "objects", server=source)
    check.MODES = NAMES
    check.check(OUT)
    lab.bench.ENV["CLUST_STREAM_OWNERS"] = "3"
    shared(OUT / "objects")
    lab.compile_server(OUT, obj, "objects-asan", server=source, sanitize=True)
    shared(OUT / "objects-asan")
    print("Preflight passed", flush=True)
    report = dict(p0=sp.check_output(["git", "rev-parse", "HEAD"], cwd=args.p0, text=True).strip(),
                  compiler=lab.bench.digest(lab.COMPILER), handler=lab.bench.digest(obj),
                  runtime=lab.bench.digest(lab.ARCHIVE), connections=1024, generators=2,
                  cycles=32768, rounds=12, samples=[],
                  files={f.name: lab.bench.digest(f) for f in [
                      *[OUT / n for n in (*NAMES, "arm64-team", "split-client")],
                      HERE / "point.cl", HERE / "domain.cl", lab.HOST / "server.cl"]})
    # Interleave widths and rotate all twelve positions exactly once.
    order = [(m, check.WIDTHS[(i + w) % 3]) for w in range(3) for i, m in enumerate(NAMES)]
    for turn in range(report["rounds"] + 1):
        shift = 7 * max(turn - 1, 0) % len(order)
        for pos, (mode, width) in enumerate(order[shift:] + order[:shift]):
            exe = check.server(OUT, mode, width)
            cycles = report["cycles"] if turn else 2048
            result = run(OUT, exe, report["connections"], cycles, report["generators"],
                         variant="clust-runtime", probe=lambda pid: check.threads(pid, width))
            assert result["requests"] == 7 * cycles
            if turn:
                report["samples"].append(dict(round=turn, position=pos, mode=mode, **result))
        print("Socket round", turn, flush=True)
        save("sockets", report)


def save(name, report):
    (OUT / (name + ".json")).write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Enable assertions")
    parser = argparse.ArgumentParser(description=__doc__)
    fallback = ROOT if (TODO / "owner_study/equal/check.py").exists() else PORT / "checkout"
    parser.add_argument("--p0", type=Path, default=fallback)
    parser.add_argument("--controls", type=Path)
    parser.add_argument("--handler", type=Path, default=PORT / "backend-comparison/pairs/release/build")
    args = parser.parse_args()
    args.p0 = args.p0.resolve()
    if args.controls:
        args.handler = args.handler.resolve()
    OUT.mkdir(exist_ok=True, parents=True)
    network(args)
