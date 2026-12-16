"""Reproduce the field, lifetime and storage comparisons against 94fe487 and Rust."""
import argparse
import json
import platform
import random
import shutil
import sys
import tempfile
from pathlib import Path
from statistics import median

HERE = Path(__file__).resolve().parent
STUDY = HERE.parent / "puro-study"
sys.path.insert(0, str(STUDY))
import checks
import study
from study import ENV, FLAGS, INPUT, ROOT, command, compiler, measure, schedule, sha, storage
from summarize import paired

BASE = "94fe487814d9b76aeb2ab2bb758447699fdac9c1"
OUT = ROOT / "target/puro-graph"
PROBE = HERE.parent / "logquery/probe.c"
RUST = ["rustc", "--edition=2021", "-Copt-level=3", "-Coverflow-checks=yes", "-Ccodegen-units=1"]
CASES = {
    "graph": (HERE / "graph.cl", HERE / "graph.rs", {"rust": [], "rust-full": ["full"]}),
    "lookup": (STUDY / "lookup.cl", STUDY / "reference.rs",
               {"rust": ["lookup", "compact", "tuned"], "rust-full": ["lookup"]}),
    "growth": (HERE / "growth.cl", HERE / "growth.rs", {"rust": [], "rust-grow": ["grow"]}),
    "gather": (HERE.parent / "logquery/gather.cl", HERE.parent / "logquery/gather.rs", {"rust": []}),
    "fold": (STUDY / "fold.cl", STUDY / "reference.rs",
             {"rust": ["fold", "compact"], "rust-full": ["fold"]}),
}


TUNED = (CASES["gather"][0], HERE / "gather.rs",
         {"rust": [], "rust-grow": ["grow"], "rust-modulo": ["modulo"],
          "rust-grow-modulo": ["grow", "modulo"]})


def prepare(d, baseline):
    # The study helpers use stock/prototype to select the two executables.
    # No experimental patch is applied here.
    (d / "tree").mkdir()
    if baseline:
        shutil.copy2(baseline, d / "stock")
    else:
        old = d / "baseline"
        old.mkdir()
        archive = d / "source.tar"
        command(["git", "archive", "-o", archive, BASE, "Cargo.toml", "Cargo.lock",
                 "cli", "compiler", "runtime", "lsp", "stdlib"], cwd=ROOT)
        command(["tar", "xf", archive], cwd=old)
        command(["cargo", "build", "--release", "--locked", "-p", "clust"], cwd=old,
                env=dict(ENV, CARGO_TARGET_DIR=str(old / "target")))
        shutil.copy2(old / "target/release/clust", d / "stock")
    command(["cargo", "build", "--release", "--locked", "-p", "clust", "-p", "clust-runtime"],
            env=ENV, cwd=ROOT)
    release = ROOT / "target/release"
    shutil.copy2(release / "clust", d / "prototype")
    shutil.copy2(release / "libclust_runtime.a", d / "libclust_runtime.a")
    assert sha(d / "stock") != sha(d / "prototype")
    return dict(base=BASE, before=sha(d / "stock"), current=sha(d / "prototype"),
                runtime=sha(d / "libclust_runtime.a"), input=INPUT.hex(),
                system=[platform.system(), platform.release(), platform.machine()],
                rustc=command(["rustc", "-V"], text=True).stdout.strip(),
                clang=command(["clang", "--version"], text=True).stdout.splitlines()[0])


def expected():
    answers = study.oracle()
    start = index = INPUT[0]
    total = 0
    for i in range(1048576):
        v = 257 if index == start else index
        total += v * 7 + 11
        index = ((v // 2) * 22695477 + 1 if i % 4 == 0 else v * 1664525 + 1013904223) % 262147
    answers["graph"] = f"{total}\n{index}\n".encode()
    state = INPUT[0]
    a = []
    for _ in range(300001):
        state = (state * 1664525 + 1013904223) & 4294967295
        a.append(state)
    answers["growth"] = f"{sum(a[i * 17 % len(a)] for i in range(len(a)))}\n".encode()
    index, total = 857, 0
    for _ in range(8000000):
        index = (index * 1664525 + 1013904223) % 1048576
        total += index * index + 17
    answers["gather"] = f"{total}\n".encode()
    return answers


def benchmark(d, name, answer, seed, builds, runs, spec=None):
    cl, rs, controls = spec or CASES[name]
    commands, samples = {}, {}
    for mode in ["before", "current", *controls]:
        dest = d / f"{name}-{mode}"
        item = samples[mode] = dict(build=[], run=[])
        if mode in controls:
            src = rs
            cfg = [arg for option in controls[mode] for arg in ("--cfg", option)]
            args, env = [*RUST, *cfg, src, "-o", dest], ENV
        else:
            src = cl
            version = "stock" if mode == "before" else "prototype"
            exe, env = compiler(d, version)
            args = [exe, "build", src, *FLAGS, "-o", dest]
            item["storage"] = storage(d, src, version, PROBE, answer)
            info = command([exe, "emit-llvm", src, *FLAGS], text=True,
                           env=dict(env, CLUST_PURO_EXPLAIN="1")).stderr
            item["plans"] = [s for s in info.splitlines() if s.startswith("PURO main local")]
        commands[mode] = (dest, args, env)
        item["source"] = sha(src)
    rng = random.Random(seed)
    for phase, rounds in (("build", builds), ("run", runs)):
        for i, pos, mode in schedule(list(commands), rounds, rng):
            dest, args, env = commands[mode]
            if phase == "build":
                dest.unlink(missing_ok=True)
                value = measure(args, env, b"", None)
                samples[mode]["binary_bytes"] = dest.stat().st_size
            else:
                value = measure([dest], ENV, INPUT, answer)
            if i:
                samples[mode][phase].append([*value, pos])
    for mode, s in samples.items():
        rss = median(x[1] for x in s["run"]) / 2**20
        elapsed = median(x[0] for x in s["run"])
        build = median(x[0] for x in s["build"])
        ratio = paired(s["run"], samples["current"]["run"])
        print(f"{name:7} {mode:10} build {build:6.2f} ms  run {elapsed:7.3f} ms  "
              f"{rss:6.2f} MiB   relative to current {tuple(round(x, 3) for x in ratio)}", flush=True)
    return dict(seed=seed, stdout=answer.decode(), samples=samples)


def layouts(d):
    # Read each subset through nested projections and update a row. Check every
    # nonempty mask, including the control that needs the full payload.
    for family, types in [("uniform", ["u64"] * 4), ("mixed", ["u8", "u64", "u16", "u32"])]:
        row = f"(({types[0]},{types[1]}),({types[2]},{types[3]}))"
        for mask in range(1, 16):
            selected = [k for k in range(4) if mask & (1 << k)]
            prints = "".join(f"println((a.at(j).{k//2}).{k%2});" for k in selected)
            source = f"""fn main():i32 {{
                var a:Array<{row}>=[];
                var i:usize=0;
                while i<37 {{a.push(((i as {types[0]},2),(3,4)));i+=1;}}
                a.set(6,((5,6),(7,8)));
                i=0;
                while i<37 {{let j=(i*17)%37;{prints}i+=1;}}
                return 0;
            }}"""
            output = "".join(f"{[j,2,3,4][k] if j != 6 else k+5}\n"
                             for j in (i*17 % 37 for i in range(37)) for k in selected)
            decision = None if mask == 15 else ("single field" if len(selected) == 1 else "compact row")
            yield checks.compare(d, f"{family}-{mask:04b}", source, output.encode(), decision,
                                 sanitize=mask != 15)


def validate(d, metadata):
    result = dict(metadata, fixtures=study.BASE)
    result["layouts"] = list(layouts(d))
    print("Validated all nested masks", flush=True)
    answers = expected()
    graph = (HERE / "graph.cl").read_text().replace(
        "unsafe* { start = (getchar() as u8) as usize; }", f"start = {INPUT[0]};")
    result["graph"] = [checks.compare(d, "graph", graph, answers["graph"], "compact row",
                                      checks=mode, sanitize=True) for mode in ("on", "off")]
    gather = CASES["gather"][0].read_text()
    result["gather"] = [checks.compare(d, "gather", gather, answers["gather"], "single field",
                                       checks=mode, sanitize=True) for mode in ("on", "off")]
    print("Validated the conditional reader and scalar gather", flush=True)
    result["tasks"] = list(checks.concurrency(d, PROBE))
    print("Validated suspension and cancellation", flush=True)
    result["corpus"] = list(checks.corpus(d))
    for row in result["corpus"]:
        print(row["checks"], row["count"], len(row["unsupported"]), row["changed_ir"], flush=True)
    return result


def topology(d, metadata):
    """Feed arbitrary edges through stdin so the compiler cannot know the topology."""
    n, steps, seed = 127, 4096, 841
    rng = random.Random(seed)
    cases = {
        "self": [(i, i) for i in range(n)],
        "ring": [((i+1) % n, (i-1) % n) for i in range(n)],
        "shared": [(i // 2, i // 4) for i in range(n)],
        "components": [(i ^ 1, i ^ 2) if i < 124 else (i, i) for i in range(n)],
    }
    for k in range(32):
        cases[f"random-{k}"] = [(rng.randrange(n), rng.randrange(n)) for _ in range(n)]
    graph = (HERE / "graph.cl").read_text()
    graph = graph.replace("262147", str(n)).replace("1048576", str(steps))
    graph = graph.replace("class Vertex", "fn edge():usize {unsafe* {return (getchar() as u8) as usize;}}\nclass Vertex")
    graph = graph.replace(f"(index * 1664525 + 1013904223) % {n}", "edge()")
    graph = graph.replace(f"(parent * 22695477 + 1) % {n}", "edge()")
    assert graph.count("= edge();") == 2
    source = d / "input.cl"
    source.write_text(graph)
    binaries, plans = {}, {}
    for mode in study.MODES:
        ir, plans[mode] = study.emit(d, source, mode)
        exe = study.compile_ir(d, ir, asan=mode == "prototype")
        binaries[mode] = d / f"walk-{mode}"
        exe.replace(binaries[mode])
    assert any("compact row" in x for x in plans["prototype"])
    rows = []
    for name, edges in cases.items():
        start = rng.randrange(n)
        # Replacing one node changes its cost and both outgoing edges.
        replacement = edges[(start + 2) % n]
        data = bytes([start] + [v for pair in edges for v in pair] + list(replacement))
        index, total, visited = start, 0, set()
        for i in range(steps):
            visited.add(index)
            total += (257 if index == start else index)*7 + 11
            pair = replacement if index == start else edges[index]
            index = pair[int(i % 4 == 0)]
        answer = f"{total}\n{index}\n".encode()
        for exe in binaries.values():
            p = command([exe], env=ENV, input=data)
            assert p.stdout == answer and not p.stderr, (name, p.stdout, p.stderr)
        rows.append(dict(name=name, start=start, visited=len(visited), total=total, final=index))
    # Preserve the observable order of destruction on an actual weak backedge.
    weak = ROOT / "examples/clust_weak_backedge/main.cl"
    for mode in study.MODES:
        ir, decisions = study.emit(d, weak, mode)
        assert not decisions
        exe = study.compile_ir(d, ir)
        measure([exe], ENV, b"", b"1\n2\n", expected_status=7)
    print("Validated runtime edges and weak backedge cleanup", flush=True)
    return dict(metadata, vertices=n, steps=steps, seed=seed, graphs=rows,
                plans=plans, weak=dict(source=sha(weak), exit=7, stdout="1\n2\n"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, help="Prebuilt release compiler at 94fe487")
    parser.add_argument("--builds", type=int, default=8)
    parser.add_argument("--runs", type=int, default=32)
    parser.add_argument("--only", choices=["validate", "graphs", "time", "tuned"])
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=OUT) as work:
        d = Path(work)
        metadata = prepare(d, args.baseline)
        if args.only in (None, "graphs"):
            report = topology(d, metadata)
            (OUT / "graphs.json").write_text(json.dumps(report, indent=2) + "\n")
        if args.only in (None, "validate"):
            report = validate(d, metadata)
            (OUT / "validation.json").write_text(json.dumps(report, indent=2) + "\n")
        if args.only in (None, "time"):
            cases = {}
            answers = expected()
            for i, name in enumerate(CASES):
                cases[name] = benchmark(d, name, answers[name], 971+i, args.builds, args.runs)
            report = dict(metadata, builds=args.builds, runs=args.runs, cases=cases)
            (OUT / "timings.json").write_text(json.dumps(report, indent=2) + "\n")
        if args.only in (None, "tuned"):
            answer = expected()["gather"]
            case = benchmark(d, "gather", answer, 1003, args.builds, 48, spec=TUNED)
            report = dict(metadata, builds=args.builds, runs=48, cases={"gather": case})
            (OUT / "tuned.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
