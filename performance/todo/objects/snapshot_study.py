"""Measure compiler snapshot elision with the original Todo repository API."""
import argparse
import json
import platform
import shutil
import subprocess as sp
from pathlib import Path
from statistics import median

from field_study import batch, bench, build, counters, emit, mutations, paired, sha


def replay_counters(probe, env, data, expected):
    result = sp.run([probe], input=data, capture_output=True, env=env, check=True)
    bench.validate(result.stdout, expected)
    copies, size, comparisons = map(int, result.stderr.split())
    return dict(copies=copies, bytes=size, comparisons=comparisons)


def check_same_length_rename(probe, env):
    # A same-length rename must still compare the stored title. Only the
    # flag-only updates can use the writeback proof.
    data = b"".join([
        bench.frame("POST", "/todos", b'{"title":"one"}'),
        bench.frame("PATCH", "/todos/1", b'{"done":true}'),
        bench.frame("PATCH", "/todos/1", b'{"title":"two"}'),
        bench.frame("PATCH", "/todos/1", b'{"done":false}'),
    ])
    return replay_counters(probe, env, data, [
        (201, dict(id=1, title="one", done=False)), (200, dict(id=1, title="one", done=True)),
        (200, dict(id=1, title="two", done=True)), (200, dict(id=1, title="two", done=False)),
    ])


def check_corpus(frozen, compiler, out):
    """Compare native IR and diagnostics independently of the Rust reference."""
    inputs = sorted(bench.ROOT.glob("examples/*/main.cl")) + sorted(bench.ROOT.glob("performance/bench/*.cl"))
    cases, changed = [], []
    for path in inputs:
        source = str(path.relative_to(bench.ROOT))
        flags = ["emit-llvm", source, "--release", "--overflow-checks=on"]
        row = dict(source=source, source_sha256=sha(path))
        for level in ("13", "14", "15"):
            env = dict(batch.ENV, CLUST_PURO_MODELS=level)
            new = sp.run([compiler, *flags], cwd=bench.ROOT, env=env, capture_output=True)
            assert new.returncode in (0, 1) and new.returncode == row.setdefault("status", new.returncode), source
            if level != "15":
                old = sp.run([frozen, *flags], cwd=bench.ROOT, env=env, capture_output=True)
                assert (old.returncode, old.stdout, old.stderr) == (new.returncode, new.stdout, new.stderr), (source, level)
            row[f"m{level}_ir"] = batch.digest(new.stdout)
            row[f"m{level}_diagnostics"] = batch.digest(new.stderr)
        if any(row["m14_" + k] != row["m15_" + k] for k in ("ir", "diagnostics")):
            changed.append(source)
        cases.append(row)
    corpus = dict(compiler=sha(compiler), frozen_compiler=sha(frozen), cases=cases, changed_m15=changed)
    (out / "corpus.json").write_text(json.dumps(corpus, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, default=bench.COMPILER)
    parser.add_argument("--baseline-compiler", required=True, type=Path)
    parser.add_argument("--baseline", type=Path, default=bench.ROOT /
                        "performance/results/2027-01-01/todo-fields/sources/baseline")
    parser.add_argument("--models", type=int, choices=[14, 15], default=14)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--rounds", type=int, default=240)
    parser.add_argument("--build-rounds", type=int, default=12)
    args = parser.parse_args()
    writeback = args.models == 15
    default_dir = "todo-writeback-study" if writeback else "todo-snapshot-study"
    out = (args.out or bench.ROOT / "target" / default_dir).resolve()
    out.mkdir(parents=True, exist_ok=True)
    compiler = args.compiler.resolve()
    frozen = args.baseline_compiler.resolve()
    bench.COMPILER = compiler
    env = dict(batch.ENV, CLUST_PURO_MODELS=str(args.models))
    env13 = dict(env, CLUST_PURO_MODELS="13")
    env14 = dict(env, CLUST_PURO_MODELS="14")
    modes = {"baseline": ("old-api", env13)}
    if writeback:
        modes["previous"] = ("old-api", env14)
    modes.update(automatic=("old-api", env), current=("current", env), flat=("flat", env))
    count = len(modes)
    if not __debug__ or args.rounds < 2 * count or args.rounds % (2 * count) or args.build_rounds < 1:
        raise SystemExit(f"Enable assertions, complete {2 * count}-round rotations and positive builds")
    profiles = {"old-api": args.baseline.resolve(), "current": batch.HERE,
                "flat": bench.HERE / "clust"}
    sources = {}
    report = dict(host=platform.platform(), cpu=platform.machine(), compiler=sha(compiler),
                  compiler_version=sp.check_output([compiler, "--version"], text=True).strip(),
                  baseline_compiler=sha(frozen), runner=sha(Path(__file__)),
                  helpers={name: sha(batch.HERE / name) for name in ["field_study.py", "batch.py", "puro.py"]},
                  clang=sp.check_output(["clang", "--version"], text=True),
                  revision=sp.check_output(["git", "rev-parse", "HEAD"], cwd=bench.ROOT, text=True).strip(),
                  hypothesis=("Omitting comparisons on proven unchanged writebacks improves Todo throughput"
                              if writeback else "A proven dead snapshot can be omitted without changing the loader API"),
                  primary_metric=f"Paired original-API M{args.models} throughput against the same source with M{args.models-1}",
                  rejection="Require the lower 95% paired bound to exceed 1.00 for a gain",
                  modes={name: [profile, settings["CLUST_PURO_MODELS"]] for name, (profile, settings) in modes.items()},
                  flags=["--release", "--overflow-checks=on", *bench.CLANG],
                  environment={k: v for k, v in env.items() if k.startswith(("CLUST_", "TODO_"))},
                  sources={}, build_samples=[], verification=[], binaries={}, ir={}, plans={}, copies={}, allocations={})
    report["compiler_sources"] = {name: sha(bench.ROOT / name) for name in [
        "compiler/io.c", "compiler/src/driver/driver.cl", "compiler/src/llvm/ir_emit.cl",
        "compiler/src/llvm/ir_expr.cl", "compiler/src/llvm/ir_module.cl", "compiler/src/puro/puro_snapshots.cl",
        "compiler/src/puro/puro_roundtrip.cl", "cli/tests/compiler_modes.rs"]}
    report["helpers"].update({name: sha(bench.ROOT / name) for name in [
        "performance/todo/bench.py", "performance/universality/report.py", "runtime/clust/check_sanitizers.py"]})
    if writeback:
        check_corpus(frozen, compiler, out)
        report["corpus"] = sha(out / "corpus.json")
    for profile, folder in profiles.items():
        stage = out / "sources" / profile
        stage.mkdir(parents=True, exist_ok=True)
        for file in (["main.cl"] if profile == "flat" else ["main.cl", "domain.cl", "repository.cl"]):
            shutil.copy2(folder / file, stage / file)
            report["sources"][str((stage / file).relative_to(out))] = sha(stage / file)
        sources[profile] = stage / "main.cl"
    # Reproduce all historical controls with the same source paths.
    report["frozen_ir"] = {}
    for profile, source in sources.items():
        for control in ([env13, env14] if writeback else [env13]):
            key = profile + "-m" + control["CLUST_PURO_MODELS"]
            bench.COMPILER = frozen
            old = out / (key + "-frozen.ll")
            emit(source, old, control, ["--release"])
            bench.COMPILER = compiler
            same = out / (key + ".ll")
            emit(source, same, control, ["--release"])
            assert old.read_bytes() == same.read_bytes(), key
            report["frozen_ir"][key] = sha(same)
    transport = out / "transport.o"
    bench.run([*bench.CLANG, "-c", "transport.c", "-o", transport])
    report["transport"] = sha(bench.HERE / "transport.c")
    payload, expected = bench.corpus(4096)
    input_path = out / "input.http"
    input_path.write_bytes(payload)
    changes, oracle = mutations()
    report.update(input_sha256=batch.digest(payload), requests=len(expected), mutation_requests=len(oracle))
    names = list(modes)
    for r in range(args.build_rounds + 1):
        order = names[r % count:] + names[:r % count]
        for mode in order:
            profile, settings = modes[mode]
            source = sources[profile]
            original = source.read_text()
            (out / mode).unlink(missing_ok=True)
            clean = build(source, out / mode, transport, settings)
            try:
                assert original.count("count == 4096") == 1
                source.write_text(original.replace("count == 4096", "count == 4095"))
                edit = build(source, out / (mode + "-edit"), transport, settings)
            finally:
                source.write_text(original)
            if r:
                report["build_samples"].extend([dict(round=r, mode=mode, kind="clean", **clean),
                                                dict(round=r, mode=mode, kind="edit", **edit)])
    batch.OUT = out
    import sys
    sys.path.insert(0, str(bench.ROOT / "runtime/clust"))
    from check_sanitizers import instrument
    fixture_dir = out / "fixtures"
    fixture_dir.mkdir(exist_ok=True)
    fixture_root = bench.ROOT / "cli/tests/fixtures"
    fixtures = {}
    originals = ["puro_snapshots", "puro_snapshots_inherited"]
    if writeback:
        originals.append("puro_roundtrip")
    for name in originals:
        target = fixture_dir / (name + ".cl")
        shutil.copy2(fixture_root / (name + ".cl"), target)
        fixtures[name] = target
    renamed = fixture_dir / "renamed.cl"
    text = fixtures["puro_snapshots"].read_text()
    for before, after in [("Record", "Envelope"), ("Repository", "Depot"),
                          ("payload", "contents"), ("visible", "enabled"),
                          ("replace", "assign"), ("overwrite", "refresh")]:
        text = text.replace(before, after)
    renamed.write_text(text)
    fixtures["renamed"] = renamed
    if writeback:
        renamed = fixture_dir / "renamed_roundtrip.cl"
        text = fixtures["puro_roundtrip"].read_text()
        for before, after in [("Entry", "Record"), ("Table", "Ledger"), ("data", "payload"),
                              ("rows", "values"), ("key", "slot"), ("fetch", "read_row"),
                              ("save", "commit"), ("toggle", "mark")]:
            text = text.replace(before, after)
        renamed.write_text(text)
        fixtures["renamed_roundtrip"] = renamed
    report["fixtures"] = {name: sha(path) for name, path in fixtures.items()}
    for name, source in fixtures.items():
        for flags in [[], ["--release"], ["--release", "--coli-only"]]:
            ir = out / "fixture.ll"
            emit(source, ir, env, flags)
            code = ir.read_text()
            assert (".snapshot0(" in code) == (name != "puro_snapshots_inherited" and "--coli-only" not in flags)
            assert ("writeback_fallback" in code) == ("roundtrip" in name and "--coli-only" not in flags)
            ir.write_text(instrument(code, "address"))
            exe = out / "fixture"
            bench.run(["clang", "-O1", "-Wno-override-module", "-fsanitize=address,undefined",
                       "-fno-sanitize-recover=all", ir, "-o", exe])
            sp.run([exe], check=True, env=env)
            report["verification"].append(["address,undefined", name, *flags])
    mutation_reply = None
    for mode, (profile, settings) in modes.items():
        exe = out / mode
        batch.check_routes(exe)
        full = payload + bench.frame("POST", "/todos", b'{"title":"full"}')
        bench.validate(sp.check_output([exe], input=full, env=settings),
                       expected + [(409, {"error": True})])
        report["binaries"][mode] = dict(sha256=sha(exe), bytes=exe.stat().st_size)
        report["ir"][mode] = sha(exe.with_suffix(".ll"))
        report["allocations"][mode] = batch.allocations(mode, payload, expected)
        report["copies"][mode] = counters(exe.with_suffix(".ll"), out / (mode + "-counter"),
                                          transport, settings, payload, expected)
        if writeback:
            probe = out / (mode + "-counter")
            report.setdefault("same_length_rename", {})[mode] = check_same_length_rename(probe, settings)
            report.setdefault("mutation_copies", {})[mode] = replay_counters(probe, settings, changes, oracle)
        log = out / (mode + "-plans.log")
        with log.open("wb") as diagnostics:
            result = sp.run([compiler, "emit-llvm", sources[profile], "--release", "--overflow-checks=on"],
                            capture_output=False, stdout=sp.PIPE, stderr=diagnostics,
                            env=dict(settings, CLUST_PURO_EXPLAIN="1"), check=True)
        assert result.stdout == exe.with_suffix(".ll").read_bytes()
        text = log.read_text()
        assert "emission fallback" not in text and "using baseline" not in text
        report["plans"][mode] = [line for line in text.splitlines() if " M14 " in line or " M15 " in line]
        if mode in ("automatic", "previous"):
            assert "M14 omit overwritten snapshot" in text
        assert text.count("M15 omit unchanged byte comparison") == int(writeback and mode == "automatic")
        if mode in ("baseline", "previous"):
            assert report["ir"][mode] == report["frozen_ir"][profile + "-m" + settings["CLUST_PURO_MODELS"]]
        if mode in ("current", "flat"):
            assert (out / (profile + "-m13.ll")).read_bytes() == result.stdout
        src, sanitized = out / "sanitized.ll", out / "sanitized"
        src.write_text(instrument(exe.with_suffix(".ll").read_text(), "address"))
        bench.run(["clang", "-O1", "-Wno-override-module", "-fsanitize=address,undefined",
                   "-fno-sanitize-recover=all", src, bench.HERE / "transport.c", "-o", sanitized])
        bench.validate(sp.check_output([sanitized], input=payload, env=settings), expected)
        actual = sp.check_output([sanitized], input=changes, env=settings)
        bench.validate(actual, oracle)
        if mutation_reply is None:
            mutation_reply = actual
        assert actual == mutation_reply
        report["verification"].append(["address,undefined", mode, len(expected), len(oracle)])
    report["mutation_sha256"] = batch.digest(mutation_reply)
    assert report["copies"]["automatic"]["bytes"] < report["copies"]["baseline"]["bytes"]
    if writeback:
        before, after = report["copies"]["previous"], report["copies"]["automatic"]
        assert before["comparisons"] == 4096 and after == dict(before, comparisons=0)
        assert after == report["copies"]["current"]
        rename = report["same_length_rename"]
        assert rename["previous"]["comparisons"] == 3
        assert rename["automatic"] == dict(rename["previous"], comparisons=1)
        mixed = report["mutation_copies"]
        report["mutation_flag_updates"] = changes.count(b'\r\n\r\n{"done":')
        assert mixed["automatic"] == mixed["current"]
        assert mixed["previous"] == dict(mixed["automatic"], comparisons=(
            mixed["automatic"]["comparisons"] + report["mutation_flag_updates"]))
    print("Frozen IR, original API, probes and sanitizer replays verified; timing begins", flush=True)
    groups = {name: [] for name in names}
    response = out / "reply.http"
    for r in range(args.rounds + 1):
        order = names if (r // count) % 2 == 0 else names[::-1]
        offset = r % count
        for position, mode in enumerate(order[offset:] + order[:offset]):
            with input_path.open("rb") as src, response.open("wb") as dst:
                ms, rss = bench.timed([out / mode], modes[mode][1], src, dst)
            reply = response.read_bytes()
            if not r:
                bench.validate(reply, expected)
            assert report.setdefault("response_sha256", batch.digest(reply)) == batch.digest(reply)
            if r:
                groups[mode].append(dict(round=r, position=position, ns=round(ms * 1e6), peak_rss_bytes=rss))
    for rows in groups.values():
        assert all(sum(x["position"] == p for x in rows) == args.rounds // count for p in range(count))
    report.update(samples=groups,
                  median_rps={mode: round(len(expected)*1e9/median(x["ns"] for x in rows))
                              for mode, rows in groups.items()},
                  automatic_over={mode: paired(rows, groups["automatic"])
                                  for mode, rows in groups.items() if mode != "automatic"},
                  baseline_over_flat=paired(groups["flat"], groups["baseline"]),
                  current_over_flat=paired(groups["flat"], groups["current"]))
    if writeback:
        report["previous_over_flat"] = paired(groups["flat"], groups["previous"])
    (out / "results.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps({key: report[key] for key in ["median_rps", "automatic_over", "copies"]}, indent=2))


if __name__ == "__main__":
    main()
