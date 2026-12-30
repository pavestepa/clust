"""Measure cumulative native PURO stages against frozen equal-width Todo binaries."""
import argparse
import json
import os
import random
from pathlib import Path
import shutil
import subprocess as sp
import sys

import compare
import batch

BASE = compare.OUT
OUT = compare.ROOT / "target/todo-puro"
MODES = ("candidate", *compare.NAMES)


def digest(path):
    return batch.digest(path.read_bytes())


def model_rules(path, stage):
    lines = [line for line in path.read_text().splitlines() if line.startswith("PURO ")]
    rules = [line for line in lines if any(f" M{i} " in line for i in range(1, 11))]
    for i in range(1, 11):
        assert any(f" M{i} " in line for line in rules) == (i <= stage), (stage, rules)
    return rules


def mutations():
    """Exercise growth, repeated identical updates, tombstones and stale reads."""
    rng = random.Random(31)
    rows, requests, expected = {}, [], []

    def add(method, key, status, result, patch=None):
        data = b"" if patch is None else json.dumps(patch, separators=(",", ":")).encode()
        requests.append(batch.bench.frame(method, f"/todos{key}", data))
        expected.append((status, result))

    for i in range(1, 65):
        rows[i] = dict(id=i, title="initial", done=False)
        add("POST", "", 201, rows[i], {"title": "initial"})
    for turn in range(2048):
        if turn % 64 == 0:
            add("GET", "", 200, list(rows.values()))
        key = rng.randrange(1, 65)
        path = f"/{key}"
        if key not in rows:
            add("GET", path, 404, {"error": True})
        elif turn % 47 == 0:
            del rows[key]
            add("DELETE", path, 200, None)
        else:
            title = rng.choice([rows[key]["title"], "x", "y" * 124, "z" * 124, 'a"b', "line\nbreak"])
            patch = {"title": title} if rng.randrange(2) else {"done": bool(rng.randrange(2))}
            rows[key] = dict(rows[key], **patch)
            add("PATCH", path, 200, rows[key], patch)
    return b"".join(requests), expected


def replay(work, stage, instrument, prior):
    bench = batch.bench
    batch.OUT = work / "batch"
    batch.OUT.mkdir(exist_ok=True)
    batch.ENV["CLUST_PURO_MODELS"] = str(stage)
    batch.SOURCES["candidate"] = batch.SOURCES["objects"]
    bench.run([*bench.CLANG, "-c", "transport.c", "-o", batch.OUT / "transport.o"])
    payload, expected = bench.corpus(4096)
    src = batch.OUT / "input.http"
    src.write_bytes(payload)
    control = json.loads((BASE / "batch/batch.json").read_text())
    for source, expected_digest in control["sources"].items():
        assert digest(bench.HERE / source) == expected_digest
    assert batch.digest(payload) == control["input_sha256"]
    result = dict(requests=len(expected), input_sha256=batch.digest(payload),
                  response_sha256=control["response_sha256"], samples=[], allocations={},
                  build=batch.build("candidate"), files={})
    ir = (batch.OUT / "candidate.ll").read_text()
    for level, marker in [(1, "%model.source ="), (2, "%model.diff ="), (2, "model.write"),
                          (4, "%model.fits ="), (5, "i64, { ptr, i64, i64 }, i1, i8 }")]:
        assert (marker in ir) == (stage >= level), marker
    with (batch.OUT / "explain.log").open("w") as log:
        output = sp.check_output([bench.COMPILER, "emit-llvm", batch.SOURCES["candidate"],
                                  "--release", "--overflow-checks=on"],
                                 env=dict(batch.ENV, CLUST_PURO_EXPLAIN="1"), stderr=log)
    assert output == ir.encode()
    result["rules"] = model_rules(batch.OUT / "explain.log", stage)
    asan = batch.OUT / "asan"
    asan_ir = batch.OUT / "asan.ll"
    asan_ir.write_text(instrument(ir, "address"))
    bench.run(["clang", "-O1", "-Wno-override-module", "-fsanitize=address,undefined",
               "-fno-sanitize-recover=all", asan_ir, "transport.c", "-o", asan])
    assert batch.digest(sp.check_output([asan], input=payload, env=batch.ENV)) == result["response_sha256"]
    changes, oracle = mutations()
    actual = sp.check_output([asan], input=changes, env=batch.ENV)
    bench.validate(actual, oracle)
    assert actual == sp.check_output([BASE / "batch/objects"], input=changes, env=batch.ENV)
    result["mutation_requests"] = len(oracle)
    result["mutation_sha256"] = batch.digest(actual)
    controls = {}
    if prior:
        controls[f"m{prior['stage']}"] = prior
    if stage >= 7:
        # Apply the same compiler to the flat source, in addition to the
        # original frozen flat build. Include the previous model stage too.
        batch.SOURCES["flat_current"] = batch.SOURCES["flat"]
        result["flat_build"] = batch.build("flat_current")
        result["flat_ir"] = digest(batch.OUT / "flat_current.ll")
        result["ir"] = digest(batch.OUT / "candidate.ll")
        if stage > 7:
            prev = json.loads((OUT / f"m{stage-1}/results.json").read_text())
            assert prev["stage"] == stage - 1 and prev["compiler"] == digest(bench.COMPILER)
            controls[f"m{stage-1}"] = prev
    names = [*batch.SOURCES, *controls]
    for name in names:
        if name in controls:
            base = OUT / name / "batch"
            ref = controls[name]["batch"]
            assert ref["response_sha256"] == result["response_sha256"]
            assert digest(base / "candidate") == ref["files"]["candidate"]
            for ext in ("", ".ll"):
                shutil.copy2(base / ("candidate" + ext), batch.OUT / (name + ext))
        elif name not in ("candidate", "flat_current"):
            assert digest(BASE / "batch" / name) == control["binaries"][name]
            for path in (name, name + ".ll"):
                shutil.copy2(BASE / "batch" / path, batch.OUT / path)
        result["files"][name] = digest(batch.OUT / name)
        batch.check_routes(batch.OUT / name)
        result["allocations"][name] = batch.allocations(name, payload, expected)
        if name in controls:
            assert result["allocations"][name] == controls[name]["batch"]["allocations"]["candidate"]
    batch.SOURCES.pop("flat_current", None)
    rounds = 120 if stage >= 7 else (36 if prior else 33)
    for turn in range(rounds + 1):
        pos = turn % len(names)
        for name in names[pos:] + names[:pos]:
            out = batch.OUT / "response.http"
            with src.open("rb") as f, out.open("wb") as g:
                ms, rss = bench.timed([batch.OUT / name], batch.ENV, f, g)
            assert digest(out) == result["response_sha256"]
            if turn:
                result["samples"].append(dict(round=turn, mode=name, elapsed_ms=ms,
                                              peak_rss_bytes=rss, rps=round(len(expected)*1000/ms)))
    return result


def main(args):
    if not __debug__:
        raise RuntimeError("Enable assertions")
    sys.path.insert(0, str(args.p0 / "performance/todo/owner_study/equal"))
    import check
    import build as lab
    from split import run
    from check_team import shared

    base = json.loads((BASE / "sockets.json").read_text())
    obj, = args.handler.glob("**/out/nativePuro.o")
    lab.COMPILER = batch.bench.COMPILER
    lab.ARCHIVE = BASE / "native.a"
    assert digest(obj) == base["handler"] and digest(lab.ARCHIVE) == base["runtime"]
    assert sp.check_output(["git", "rev-parse", "HEAD"], cwd=args.p0, text=True).strip() == base["p0"]
    for path in [lab.HOST / "server.cl", compare.HERE / "domain.cl", compare.HERE / "point.cl"]:
        assert digest(path) == base["files"][path.name]
    source = compare.point_source(lab.HOST)
    for stage in args.stages:
        work = OUT / f"m{stage}"
        work.mkdir(parents=True, exist_ok=True)
        for name in (*compare.NAMES, "arm64-team", "split-client"):
            assert digest(BASE / name) == base["files"][name]
            shutil.copy2(BASE / name, work / name)
        prior = None
        check.MODES = MODES
        if stage >= 6:
            baseline = "m6" if stage >= 7 else "m5"
            prior = json.loads((OUT / baseline / "results.json").read_text())
            assert baseline == f"m{prior['stage']}"
            for key in ("handler", "p0", "runtime", "connections", "cycles", "generators"):
                assert prior[key] == base[key]
            assert digest(OUT / baseline / "candidate") == prior["files"]["candidate"]
            shutil.copy2(OUT / baseline / "candidate", work / baseline)
            check.MODES = (*MODES, baseline)
        lab.bench.ENV["CLUST_PURO_MODELS"] = str(stage)
        # Save native PURO decisions from the exact build that enters the rotation.
        with (work / "explain.log").open("w") as log:
            old = os.dup(2)
            try:
                os.dup2(log.fileno(), 2)
                lab.bench.ENV["CLUST_PURO_EXPLAIN"] = "1"
                lab.compile_server(work, obj, "candidate", server=source)
            finally:
                lab.bench.ENV.pop("CLUST_PURO_EXPLAIN", None)
                os.dup2(old, 2)
                os.close(old)
        # The point adapter uses an external codec and a native row table.
        rules = model_rules(work / "explain.log", min(stage, 6))
        check.check(work)
        lab.bench.ENV["CLUST_STREAM_OWNERS"] = "3"
        shared(work / "candidate")
        lab.compile_server(work, obj, "candidate-asan", server=source, sanitize=True)
        shared(work / "candidate-asan")
        report = {key: base[key] for key in ("p0", "handler", "runtime", "connections", "generators", "cycles")}
        rounds = args.rounds if args.rounds is not None else len(check.MODES) * 3
        report.update(stage=stage, rules=rules, files=dict(base["files"], candidate=digest(work / "candidate")),
                      compiler=digest(lab.COMPILER), rounds=rounds, samples=[], batch=replay(work, stage, lab.instrument, prior))
        if prior:
            report["files"][baseline] = digest(work / baseline)
            report[baseline + "_compiler"] = prior["compiler"]
            assert prior["batch"]["allocations"]["candidate"] == report["batch"]["allocations"][baseline]
        print("Validated M", stage, report["batch"]["allocations"], flush=True)
        order = [(name, check.WIDTHS[(i + w) % 3]) for w in range(3) for i, name in enumerate(check.MODES)]
        for turn in range(rounds + 1):
            shift = (7 * max(turn - 1, 0) + stage) % len(order)
            for pos, (mode, width) in enumerate(order[shift:] + order[:shift]):
                exe = check.server(work, mode, width)
                cycles = report["cycles"] if turn else 2048
                result = run(work, exe, report["connections"], cycles, report["generators"],
                             variant="clust-runtime", probe=lambda pid: check.threads(pid, width))
                assert result["requests"] == 7 * cycles
                if turn:
                    report["samples"].append(dict(round=turn, position=pos, mode=mode, **result))
            (work / "results.json").write_text(json.dumps(report, indent=2) + "\n")
            print("M", stage, "round", turn, flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--p0", type=Path, default=compare.PORT / "checkout")
    parser.add_argument("--handler", type=Path, default=compare.PORT / "backend-comparison/pairs/release/build")
    parser.add_argument("--rounds", type=int)
    parser.add_argument("--stages", nargs="+", type=int, choices=range(11), default=range(1, 6))
    main(parser.parse_args())
