"""Cross-check the current compiler against the archived baseline and explicit oracles."""
import hashlib
import json
import random
import tempfile
from pathlib import Path
from statistics import median
from time import perf_counter_ns

import checks
from ranges import BASE, ENV, FLAGS, RESULT, RUST, command, prepare, sha, study
from application import refactor
from study import ROOT, measure, schedule
from measure import corpus, reference, stress
from scale import program, timings


def chains(d):
    for count in (512, 1024):
        code, result = program(count, True)
        src = d / "chain.cl"
        src.write_text(code)
        for enabled in (False, True):
            cli, env = study.compiler(d, "prototype")
            if not enabled:
                env["CLUST_PURO"] = "off"
            r = command([cli, "emit-llvm", src, *FLAGS],
                        env=dict(env, CLUST_PURO_EXPLAIN="1"), text=True)
            assert ("streaming reduction" in r.stderr) == enabled
            p = command([study.compile_ir(d, r.stdout)], env=ENV)
            assert p.stdout == f"{result}\n".encode()
            yield dict(helpers=count, puro=enabled, ir_bytes=len(r.stdout),
                       output=result, source=sha(src))


def compilation(d):
    # Disable PURO on both sides to isolate changes to COLI. Require identical
    # output even in the control with many independent leaf functions.
    for count, forward in ((512, False), (256, True)):
        code, _ = program(count, forward)
        src = d / "scale.cl"
        src.write_text(code)
        digest = None
        values = {"stock": [], "current": []}
        for i, pos, label in schedule(list(values), 12, random.Random(14791)):
            cli, env = study.compiler(d, "stock" if label == "stock" else "prototype")
            env.update(CLUST_PURO="off", CLUST_COMPILER_TIMINGS="1")
            start = perf_counter_ns()
            r = command([cli, "emit-llvm", src, *FLAGS], env=env)
            ms = (perf_counter_ns() - start) / 1e6
            ir = hashlib.sha256(r.stdout).hexdigest()
            if digest is None:
                digest = ir
            assert digest == ir
            if i:
                values[label].append([ms, timings(r.stderr)["result loans"], pos])
        print("COLI", count, [[round(median(x[j] for x in s), 3) for j in (0, 1)]
                              for s in values.values()], flush=True)
        yield dict(functions=count, forward=forward, source=sha(src), ir=digest, samples=values)


def generator(d):
    # The existing LCG benchmark returns the high byte as the process exit
    # status. Compute it independently by powering the affine map modulo 2^32.
    state, n = 12345, 10**9
    a, b = 1664525, 1013904223
    while n:
        if n & 1:
            state = (a * state + b) % 2**32
        a, b = a * a % 2**32, (a + 1) * b % 2**32
        n >>= 1
    expected = state >> 24
    for ext in ("cl", "rs"):
        (d / ("lcg." + ext)).write_bytes(command(
            ["git", "show", f"{BASE}:performance/bench/lcg.{ext}"], cwd=ROOT).stdout)
    command([*RUST, d / "lcg.rs", "-o", d / "rust"], env=ENV)
    values = {"stock": [], "current": [], "rust": []}
    for label in ("stock", "current"):
        cli, env = study.compiler(d, "stock" if label == "stock" else "prototype")
        command([cli, "build", d / "lcg.cl", *FLAGS, "-o", d / ("lcg_" + label)], env=env)
    for i, pos, label in schedule(list(values), 9, random.Random(241)):
        exe = d / ("rust" if label == "rust" else "lcg_" + label)
        sample = measure([exe], ENV, b"", b"", expected_status=expected)
        if i:
            values[label].append([*sample, pos])
    print("LCG", [round(median(x[0] for x in s), 3) for s in values.values()], flush=True)
    return dict(exit=expected, samples=values)


def logquery(d):
    body = command(["git", "show", f"{BASE}:performance/logquery/main.cl"],
                   cwd=ROOT, text=True).stdout
    corpus(d / "log", 400000)
    inputs = [(v, reference(v, False)) for v in [(d / "log").read_bytes(), *stress()]]
    for helper in (False, True):
        src = d / "query.cl"
        src.write_text(refactor(body) if helper else body)
        for mode in ("stock", "prototype"):
            name = "current" if mode == "prototype" else mode
            ir, plans = study.emit(d, src, mode)
            assert any("streaming reduction" in s for s in plans) == (not helper or name == "current")
            exe = study.compile_ir(d, ir)
            for raw, expected in inputs:
                assert command([exe], env=ENV, input=raw).stdout == expected
            exe = study.compile_ir(d, ir, ROOT / "performance/logquery/probe.c")
            # A pipe changes batch size. Use the same input file as application.py.
            with (d / "log").open("rb") as stream:
                r = command([exe], env=ENV, stdin=stream)
            assert r.stdout == inputs[0][1]
            requests, requested, peak, rest = map(int, r.stderr.split())
            assert rest == 0
            yield dict(helper=helper, mode=name, requests=requests, requested=requested,
                       peak=peak, inputs=len(inputs), source=sha(src))


def check(d):
    digests = prepare(d)
    # The historical checks use "prototype" as the name of the candidate.
    (d / "current").replace(d / "prototype")
    (d / "tree").mkdir(exist_ok=True)
    data = dict(base=BASE, compiler=digests["current"], compilation=list(compilation(d)),
                generator=generator(d), folds=list(checks.folds(d)), corpus=list(checks.corpus(d)))
    print("Forwarding cases", len(data["folds"]), "corpus", data["corpus"], flush=True)
    data["chains"] = list(chains(d))
    print("Chains", data["chains"], flush=True)
    data["application"] = list(logquery(d))
    print("LogQuery", data["application"], flush=True)
    (RESULT / "validation.json").write_text(json.dumps(data, indent=2) + "\n")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Assertions must be enabled")
    RESULT.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=RESULT) as tmp:
        check(Path(tmp))
