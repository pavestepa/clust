"""Checked model plans versus pinned PURO, M10 and three native references."""
import argparse
import csv
import json
import platform
import re
import shutil
import subprocess as sp
import sys
from pathlib import Path
from statistics import median

import build
import corpus
from corpus import HERE, NAMES, ROOT, digest
import measure
import semantic
from report import paired

sys.path.insert(0, str(HERE.parent / "todo/objects"))
import batch
from batch import bench

OUT = ROOT / "target/model-study"
semantic.OUT = build.OUT = corpus.OUT = measure.OUT = batch.OUT = OUT
BASE = OUT / "original"
RELEASE = ROOT / "target/release/clust"
CLUST = {"puro": 0, "m10": 10, "u11": 11, "u12": 12, "u13": 13}
EXTERNAL = ["rust", "cpp", "arm64"]
SOURCES = {"kernel": OUT / "kernels.cl", "model": HERE / "model_kernels.cl",
           "todo": batch.HERE / "main.cl", "flat": bench.HERE / "clust/main.cl"}
ENV = dict(batch.ENV, CLUST_RUSTC="/missing", CLUST_CARGO="/missing")
ENV.pop("TODO_BATCH")
ENV["CLUST_PURO"] = "optimize"


def write(path, data):
    path.write_text(json.dumps(data, indent=2) + "\n")


def name(profile, mode):
    if profile == "flat":
        return "todo-flat-" + mode
    if profile == "todo":
        return "todo-" + mode
    if mode in EXTERNAL:
        return mode
    return profile + "-" + mode


def emit(profile, mode, compiler, explain=True):
    env = dict(ENV)
    # The archived "puro" control predates U13 becoming the default.
    if mode is None:
        env.pop("CLUST_PURO", None)
        env.pop("CLUST_PURO_MODELS", None)
    else:
        env["CLUST_PURO_MODELS"] = str(CLUST[mode])
    if explain:
        env["CLUST_PURO_EXPLAIN"] = "1"
    p = sp.run([compiler, "emit-llvm", SOURCES[profile], "--release", "--overflow-checks=on"],
               env=env, cwd=ROOT, capture_output=True, timeout=120)
    log = p.stderr.decode()
    if p.returncode or "emission fallback" in log or "using baseline" in log:
        raise RuntimeError(log[-2000:])
    return p.stdout, [s for s in log.splitlines() if
                      re.search(r"^PURO .*?\bM(?:10|[1-9]) ", s) or s.startswith("LIRA model candidates=")]


def compile_mode(info, links, mode, payload, expected):
    compiler = BASE if mode in ("puro", "m10") else RELEASE
    kernels = []
    for profile in SOURCES:
        target = name(profile, mode)
        ir, plans = emit(profile, mode, compiler)
        path = OUT / (target + ".ll")
        path.write_bytes(ir)
        info["plans"][target] = plans
        info["ir"][target] = digest(path)
        # Ensure diagnostics, compiler changes and the stage selector do not
        # alter either reference. Compare the IR before invoking Clang.
        assert emit(profile, mode, RELEASE, False)[0] == ir, target
        if mode == "u13":
            assert emit(profile, None, RELEASE, False)[0] == ir, target
        if profile in ("todo", "flat"):
            bench.run([*bench.CLANG, path, OUT / "transport.o", "-o", OUT / target])
            batch.check_routes(OUT / target)
            info["allocations"][target] = batch.allocations(target, payload, expected)
            info["binaries"][target] = digest(OUT / target)
        else:
            build.run(*build.CLANG, path, "-o", OUT / (target + ".o"))
            info["objects"][target] = digest(OUT / (target + ".o"))
            probe = OUT / (target + "-probe.ll")
            probe.write_bytes(ir.replace(b"@realloc(", b"@probe_realloc(")
                              .replace(b"@free(", b"@probe_free("))
            build.run(*build.CLANG, probe, "-o", OUT / (target + "-probe.o"))
            kernels.append(target)
    build.verify(info, links, kernels, {target: NAMES for target in kernels})


def controls(info, payload, expected):
    bench.run([*bench.CLANG, "-c", "transport.c", "-o", OUT / "transport.o"])
    bench.run(["clang++", "-std=c++20", "-O3", "-mcpu=native", batch.HERE / "reference.cpp",
               OUT / "transport.o", "-o", OUT / "todo-cpp"])
    batch.check_routes(OUT / "todo-cpp")
    bench.run([*bench.CLANG, "direct.s", "-o", OUT / "todo-arm64"])
    rust = bench.BUILD / "rust"
    bench.run(["cargo", "build", "--release", "--offline", "--locked", "--bin", "todo-hyper",
               "--manifest-path", "axum/Cargo.toml", "--target-dir", rust], env=batch.ENV)
    shutil.copy2(rust / "release/todo-hyper", OUT / "todo-rust")
    for mode in EXTERNAL:
        target = name("todo", mode)
        info["binaries"][target] = digest(OUT / target)
        bench.validate(sp.check_output([OUT / target], env=batch.ENV, input=payload), expected)


def prepare(reuse, payload, expected):
    if not reuse:
        semantic.prepare(BASE, models=0)
    info = json.loads((OUT / "controls.json").read_text())
    assert info["compiler"] == digest(BASE)
    assert info["model"] == digest(OUT / "cases.bin")
    assert info["source"] == digest(OUT / "kernels.cl")
    for file, key in info["sources"].items():
        assert digest(ROOT / file) == key, file
    for fixture, row in info["fixtures"].items():
        assert digest(OUT / (fixture + ".bin")) == row["sha256"]
    for file, key in info["binaries"].items():
        assert digest(OUT / file) == key
    (OUT / "input.http").write_bytes(payload)
    info["original_ir"] = info.pop("ir")
    info.update(host=platform.platform(), cpu=platform.machine(), release=digest(RELEASE), ir={}, plans={}, allocations={}, vectors={}, objects={},
                requests=len(expected), input_sha256=batch.digest(payload))
    files = [Path(__file__).resolve(), HERE / "semantic.py", HERE.parent / "logquery/probe.c",
             bench.HERE / "allocations.c", HERE / "model_kernels.cl", batch.HERE / "reference.cpp",
             batch.HERE / "main.cl", batch.HERE / "repository.cl", batch.HERE / "domain.cl",
             SOURCES["flat"], bench.HERE / "direct.s", bench.HERE / "transport.c", bench.HERE / "bench.py",
             bench.HERE / "axum/Cargo.lock", *sorted((bench.HERE / "axum/src").rglob("*.rs"))]
    info["sources"].update({str(p.relative_to(ROOT)): digest(p) for p in files})
    build.run(*build.CLANG, HERE.parent / "logquery/probe.c", "-o", OUT / "probe.o")
    controls(info, payload, expected)
    links = build.link_flags()
    for mode in CLUST:
        compile_mode(info, links, mode, payload, expected)
    assert info["ir"]["kernel-puro"] == info["original_ir"]
    for mode in [*CLUST, "cpp"]:
        full = payload + bench.frame("POST", "/todos", b'{"title":"full"}')
        bench.validate(sp.check_output([OUT / name("todo", mode)], input=full, env=batch.ENV),
                       expected + [(409, {"error": True})])
    write(OUT / "build.json", info)
    return info


def todo(mode, info, expected, warmup):
    dst = OUT / "reply.http"
    with (OUT / "input.http").open("rb") as src, dst.open("wb") as stream:
        ms, rss = bench.timed([OUT / name("todo", mode)], batch.ENV, src, stream)
    data = dst.read_bytes()
    if warmup or mode == "rust":
        bench.validate(data, expected)
    if mode != "rust":
        key = batch.digest(data)
        assert info.setdefault("response_sha256", key) == key
    return dict(ns=round(ms * 1e6), peak_rss_bytes=rss)


def run(stage, info, expected):
    candidate = "u" + str(stage)
    before = "m10" if stage == 11 else "u" + str(stage - 1)
    modes = [candidate, "puro", "m10", *EXTERNAL]
    if before not in modes:
        modes.append(before)
    cases = semantic.cases()
    todo_modes = modes + ["flat-puro", "flat-" + candidate]
    samples = []
    tests = [("todo", "todo", len(expected))]
    for profile in ("kernel", "model"):
        for kernel in NAMES:
            reps = cases[kernel]["reps"]
            # The class-based world performs 32 full passes. Keep long
            # invocations bounded and give all controls the same work.
            if profile == "model":
                reps = dict(kv=24576, mq=12288, logs=24, world=128, graph=2048)[kernel]
            tests.append((profile, kernel, reps))
    for profile, kernel, reps in tests:
        order = todo_modes if profile == "todo" else modes
        count = len(order) * (6 if profile == "todo" else 2)
        for i in range(count + 1):
            offset = i % len(order)
            for pos, mode in enumerate(order[offset:] + order[:offset]):
                if profile == "todo":
                    row = todo(mode, info, expected, i == 0)
                else:
                    case = dict(kernel=kernel, reps=reps, op="cpu")
                    row = measure.sample(case, name(profile, mode), info, {})
                if i:
                    samples.append(dict(profile=profile, kernel=kernel, reps=reps, round=i,
                                        position=pos, mode=mode, **row))
        print(candidate, profile, kernel, count, "rounds", flush=True)
    data = dict(stage=candidate, previous=before, modes=modes, todo_modes=todo_modes, samples=samples,
                response_sha256=info["response_sha256"], build=digest(OUT / "build.json"))
    write(OUT / (candidate + ".json"), data)
    summarize(data, OUT)


def summarize(data, folder):
    modes, candidate = data["modes"], data["stage"]
    groups = {}
    for row in data["samples"]:
        test = (row["profile"], row["kernel"])
        modes = data["todo_modes"] if row["profile"] == "todo" else data["modes"]
        assert row["ns"] > 0 and row["mode"] in modes
        assert modes[(row["round"] + row["position"]) % len(modes)] == row["mode"]
        group = groups.setdefault(test, {key: [] for key in modes})[row["mode"]]
        assert row["round"] == len(group) + 1
        group.append(row)
    assert set(groups) == {("todo", "todo")} | {(p, k) for p in ["kernel", "model"] for k in NAMES}
    rows = []
    for (profile, kernel), group in groups.items():
        rounds = len(group) * (6 if profile == "todo" else 2)
        assert all(len(g) == rounds for g in group.values())
        reps, = {s["reps"] for g in group.values() for s in g}
        row = dict(profile=profile, kernel=kernel, reps=reps, rounds=rounds,
                   unit="requests/s" if profile == "todo" else "ns/call")
        for mode, g in group.items():
            value = median(r["ns"] for r in g) / reps
            row[mode] = round(1e9/value if profile == "todo" else value, 2)
        for ref in group:
            if ref == candidate:
                continue
            for label, ratio in zip(["delta", "low", "high"], paired(group[ref], group[candidate])):
                row[label + "_pct_vs_" + ref] = round(100 * (ratio - 1), 3)
        rows.append(row)
    with (folder / (candidate + ".csv")).open("w", newline="") as stream:
        writer = csv.DictWriter(stream, fieldnames=list(rows[0]), lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reuse-controls", action="store_true")
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    if not __debug__:
        raise RuntimeError("Enable Python assertions")
    if args.report:
        for stage in ("u11", "u12", "u13"):
            data = json.loads((args.report / (stage + ".json")).read_text())
            assert data["build"] == digest(args.report / "build.json")
            summarize(data, args.report)
        return
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise RuntimeError("Use Darwin on Apple Silicon")
    OUT.mkdir(exist_ok=True, parents=True)
    if not BASE.exists():
        shutil.copy2(RELEASE, BASE)
    payload, expected = bench.corpus(4096)
    info = prepare(args.reuse_controls, payload, expected)
    for stage in (11, 12, 13):
        run(stage, info, expected)


if __name__ == "__main__":
    main()
