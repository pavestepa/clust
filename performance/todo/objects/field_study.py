"""Compare field-specific repository commands with a frozen full-update source."""
import argparse
import json
import platform
import shutil
import subprocess as sp
import sys
from pathlib import Path
from statistics import median

from puro import mutations
import batch
from batch import bench

sys.path.insert(0, str(bench.ROOT / "performance/universality"))
from report import paired

COUNTER = r"""
#include <stdint.h>
#include <stdio.h>
static uint64_t copies, bytes, comparisons;
void field_copy(uint64_t n) { copies++; bytes += n; }
void field_compare(void) { comparisons++; }
__attribute__((destructor)) static void report(void) {
    fprintf(stderr, "%llu %llu %llu\n", (unsigned long long)copies,
            (unsigned long long)bytes, (unsigned long long)comparisons);
}
"""


def sha(path):
    return batch.digest(path.read_bytes())


def emit(source, ir, env, flags):
    with ir.open("wb") as stream:
        front, rss = bench.timed([bench.COMPILER, "emit-llvm", source,
                                  "--overflow-checks=on", *flags], env, dst=stream)
    return front, rss


def build(source, exe, transport, env, flags=("--release",)):
    ir = exe.with_suffix(".ll")
    front, rss = emit(source, ir, env, flags)
    back, clang_rss = bench.timed([*bench.CLANG, ir, transport, "-o", exe], env)
    return dict(ns=round((front + back) * 1e6), peak_rss_bytes=max(rss, clang_rss))


def counters(ir, exe, transport, env, payload, expected):
    # Count only the model setter fast paths, independently of timing.
    lines = ["declare void @field_copy(i64)", "declare void @field_compare()"]
    for line in ir.read_text().splitlines():
        if "call void @llvm.memmove.p0.p0.i64(" in line and "%model.source" in line:
            lines.append("  call void @field_copy(i64 %model.n)")
        if "call i32 @memcmp(" in line and "%model.source" in line:
            lines.append("  call void @field_compare()")
        lines.append(line)
    probe = exe.with_suffix(".ll")
    probe.write_text("\n".join(lines) + "\n")
    helper = exe.parent / "counter.c"
    helper.write_text(COUNTER)
    bench.run([*bench.CLANG, probe, helper, transport, "-o", exe])
    result = sp.run([exe], input=payload, env=env, capture_output=True, check=True)
    bench.validate(result.stdout, expected)
    copies, size, comparisons = map(int, result.stderr.split())
    return dict(copies=copies, bytes=size, comparisons=comparisons)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", required=True, type=Path,
                        help="Frozen main.cl, domain.cl and repository.cl directory")
    parser.add_argument("--out", type=Path, default=bench.ROOT / "target/todo-field-updates/run")
    parser.add_argument("--rounds", type=int, default=240)
    parser.add_argument("--build-rounds", type=int, default=9)
    args = parser.parse_args()
    if not __debug__ or args.rounds < 6 or args.rounds % 6 or args.build_rounds < 1:
        raise SystemExit("Enable assertions; use complete six-round rotations and positive builds")
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    env = dict(batch.ENV, CLUST_PURO_MODELS="13")
    # Match the confirmation's 16 KiB buffered stdio transport for every mode.
    report = dict(host=platform.platform(), cpu=platform.machine(),
                  revision=sp.check_output(["git", "rev-parse", "HEAD"], cwd=bench.ROOT, text=True).strip(),
                  compiler=sha(bench.COMPILER),
                  version=sp.check_output([bench.COMPILER, "--version"], text=True).strip(),
                  clang=sp.check_output(["clang", "--version"], text=True),
                  runner=sha(Path(__file__)), model_level=13,
                  environment={key: value for key, value in env.items()
                               if key.startswith(("CLUST_", "TODO_"))},
                  hypothesis="Field commands avoid unchanged-title checks and overwritten snapshots",
                  primary_metric="Paired end-to-end replay throughput versus the full update API",
                  rejection="Reject a speed claim if the 95% paired interval includes 1.00",
                  build_flags=["--release", "--overflow-checks=on", *bench.CLANG],
                  sources={}, build_samples=[], binaries={}, ir={}, allocations={}, copies={})
    sources = {}
    for name, folder in [("baseline", args.baseline.resolve()), ("fields", batch.HERE)]:
        stage = out / "sources" / name
        stage.mkdir(parents=True, exist_ok=True)
        for file in ("main.cl", "domain.cl", "repository.cl"):
            shutil.copy2(folder / file, stage / file)
        sources[name] = stage / "main.cl"
    flat = out / "sources/flat"
    flat.mkdir(exist_ok=True)
    shutil.copy2(bench.HERE / "clust/main.cl", flat / "main.cl")
    sources["flat"] = flat / "main.cl"
    for file in (out / "sources").rglob("*.cl"):
        report["sources"][str(file.relative_to(out))] = sha(file)
    report["transport"] = sha(bench.HERE / "transport.c")
    transport = out / "transport.o"
    bench.run([*bench.CLANG, "-c", "transport.c", "-o", transport])
    payload, expected = bench.corpus(4096)
    input_path = out / "input.http"
    input_path.write_bytes(payload)
    report.update(input_sha256=batch.digest(payload), requests=len(expected))
    names = list(sources)
    # Build order rotates, with a warm-up excluded from the recorded samples.
    # Edited builds start from the same original source and warmed outputs.
    for r in range(args.build_rounds + 1):
        order = names[r % 3:] + names[:r % 3]
        for name in order:
            source, exe = sources[name], out / name
            original = source.read_text()
            exe.unlink(missing_ok=True)
            clean = build(source, exe, transport, env)
            try:
                assert original.count("count == 4096") == 1
                source.write_text(original.replace("count == 4096", "count == 4095"))
                edit = build(source, out / (name + "-edit"), transport, env)
            finally:
                source.write_text(original)
            if r:
                report["build_samples"].extend([
                    dict(round=r, mode=name, kind="clean", **clean),
                    dict(round=r, mode=name, kind="edit", **edit)])
    batch.OUT = out
    for name in names:
        exe = out / name
        batch.check_routes(exe)
        full = payload + bench.frame("POST", "/todos", b'{"title":"full"}')
        bench.validate(sp.check_output([exe], input=full, env=env),
                       expected + [(409, {"error": True})])
        report["allocations"][name] = batch.allocations(name, payload, expected)
        report["binaries"][name] = dict(sha256=sha(exe), bytes=exe.stat().st_size)
        report["ir"][name] = sha(exe.with_suffix(".ll"))
        report["copies"][name] = counters(exe.with_suffix(".ll"), out / (name + "-counter"),
                                          transport, env, payload, expected)
    # Exercise field isolation and independent snapshots under both planning
    # modes and build profiles, plus instrumented emitted Clust code.
    sys.path.insert(0, str(bench.ROOT / "runtime/clust"))
    from check_sanitizers import instrument
    fixture = batch.HERE / "field_updates.cl"
    report["fixture"] = sha(fixture)
    report["mutation_generator"] = sha(batch.HERE / "puro.py")
    changes, oracle = mutations()
    mutation_reply = None
    report["verification"] = []
    for flags in [[], ["--release"], ["--coli-only"], ["--release", "--coli-only"]]:
        exe = out / "field-test"
        build(fixture, exe, transport, env, flags)
        sp.run([exe], check=True, env=env)
        report["verification"].append(["execute", *flags])
    # Instrument the ownership assertions too, including snapshots retained
    # across updates and deletion of their repository row.
    emit(fixture, out / "field-test.ll", env, ["--release"])
    (out / "field-test-asan.ll").write_text(instrument((out / "field-test.ll").read_text(), "address"))
    bench.run(["clang", "-O1", "-Wno-override-module", "-fsanitize=address,undefined",
               "-fno-sanitize-recover=all", out / "field-test-asan.ll", "-o", out / "field-test-asan"])
    sp.run([out / "field-test-asan"], check=True, env=env)
    report["verification"].append(["address,undefined", "ownership fixture"])
    for name in names:
        src, exe = out / "sanitized.ll", out / "sanitized"
        src.write_text(instrument((out / (name + ".ll")).read_text(), "address"))
        bench.run(["clang", "-O1", "-Wno-override-module", "-fsanitize=address,undefined",
                   "-fno-sanitize-recover=all", src, bench.HERE / "transport.c", "-o", exe])
        reply = sp.check_output([exe], input=payload, env=env)
        bench.validate(reply, expected)
        report["verification"].append(["address,undefined", name, len(expected)])
        actual = sp.check_output([exe], input=changes, env=env)
        bench.validate(actual, oracle)
        if mutation_reply is None:
            mutation_reply = actual
        assert actual == mutation_reply
        report["verification"].append(["address,undefined", name, "mutations", len(oracle)])
    report.update(mutation_requests=len(oracle), mutation_sha256=batch.digest(mutation_reply))
    print("Build, ownership, HTTP, allocation and sanitizer checks passed; starting timed rotations", flush=True)
    groups = {name: [] for name in names}
    response = out / "reply.http"
    for r in range(args.rounds + 1):
        order = names if (r // 3) % 2 == 0 else names[::-1]
        offset = r % 3
        for pos, name in enumerate(order[offset:] + order[:offset]):
            with input_path.open("rb") as src, response.open("wb") as dst:
                ms, rss = bench.timed([out / name], env, src, dst)
            reply = response.read_bytes()
            if r == 0:
                bench.validate(reply, expected)
            assert report.setdefault("response_sha256", batch.digest(reply)) == batch.digest(reply)
            if r:
                groups[name].append(dict(round=r, position=pos, ns=round(ms * 1e6), peak_rss_bytes=rss))
    for rows in groups.values():
        assert all(sum(row["position"] == pos for row in rows) == args.rounds // 3 for pos in range(3))
    report.update(samples=groups,
                  median_rps={name: round(len(expected) * 1e9 / median(x["ns"] for x in rows))
                              for name, rows in groups.items()},
                  fields_over_baseline=paired(groups["baseline"], groups["fields"]),
                  baseline_over_flat=paired(groups["flat"], groups["baseline"]),
                  fields_over_flat=paired(groups["flat"], groups["fields"]))
    (out / "results.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps({key: report[key] for key in ["median_rps", "fields_over_baseline",
                                                 "baseline_over_flat", "fields_over_flat", "copies"]}, indent=2))


if __name__ == "__main__":
    main()
