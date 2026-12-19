"""Differential checks and timings for the local COLI alias examples on Apple Silicon."""
import argparse
import hashlib
import json
import platform
import random
import statistics
import subprocess as sp
import sys
from corpus import compile_one, run, FLAGS
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
WORK = ROOT / "target/aliases"
KINDS = ("local", "alternate", "forward")
VARIANTS = ("clust", "rust", "arm64", "old_control", "new_control")
MASK = (1 << 64) - 1
SEEDS = (0, 1, 5, 0xAAAAAAAAAAAAAAAA, 0xFEDCBA9876543210, 1 << 63, MASK)
SIZES = (*range(66), 127, 128, 129, 4095, 4096, 4097)
CC = ["clang", "-O3", "-mcpu=native"]


def oracle(kind, x, n):
    def ror(v):
        return ((v >> 11) | (v << 53)) & MASK

    y = x ^ 101
    while n:
        if kind == "local":
            x ^= (x << 13) & MASK
            x ^= x >> 7
            x ^= (x << 17) & MASK
        elif kind == "alternate":
            x ^= (y << 11) & MASK
            y ^= (x >> 3) ^ n
        elif kind == "forward":
            x = ror(x) ^ n
            x = ror(x) ^ (x >> 19)
        n -= 1
    return (x ^ y) if kind == "alternate" else x


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def output(*cmd):
    return sp.check_output(cmd, text=True, timeout=120).strip()


def control(kind, src):
    decl, alias, root = {
        "local": ("    let read = state;", "read.", "state."),
        "alternate": ("    var other = pair;", "other.", "pair."),
        "forward": ("    let observer = forward(state);", "observer.", "state."),
    }[kind]
    assert decl in src and alias in src
    return src.replace(decl, "").replace(alias, root)


def build(kind, folder, args):
    src = HERE / (kind + ".cl")
    rejected = sp.run([args.old, "check", src], stdout=sp.PIPE, stderr=sp.STDOUT,
                      text=True, timeout=120)
    if rejected.returncode == 0 or "E0381" not in rejected.stdout:
        raise RuntimeError(f"Expected E0381 from old COLI for {src}\n{rejected.stdout}")
    sp.run([args.new, "check", src], check=True, timeout=120)
    ir = folder / (kind + ".ll")
    with ir.open("wb") as stream:
        sp.run([args.new, "emit-llvm", src, *FLAGS], stdout=stream,
               check=True, timeout=120)
    commands = {
        "clust": CC + ["-Wno-override-module", "-c", ir],
        "rust": ["rustc", HERE / "kernels.rs", "--edition=2021", "--crate-type=lib",
                 "--emit=obj", "-Copt-level=3", "-Ctarget-cpu=native",
                 "-Ccodegen-units=1", "-Cpanic=abort", "-Coverflow-checks=yes",
                 "--cfg", kind],
        "arm64": CC + ["-c", HERE / "kernels.S", "-D" + kind],
    }
    single = folder / (kind + "-control.cl")
    single.write_text(control(kind, src.read_text()))
    for tag in ("old", "new"):
        module = folder / (kind + "-" + tag + ".ll")
        with module.open("wb") as stream:
            sp.run([getattr(args, tag), "emit-llvm", single, *FLAGS], stdout=stream, check=True)
        commands[tag + "_control"] = CC + ["-Wno-override-module", "-c", module]
    programs = {}
    meta = {"source_sha256": digest(src), "ir_sha256": digest(ir), "objects": {}}
    for lang, command in commands.items():
        exe = folder / (kind + "-" + lang)
        obj = exe.with_suffix(".o")
        sp.run([*command, "-o", obj], check=True, timeout=120)
        meta["objects"][lang] = {"sha256": digest(obj),
                                 "undefined": output("nm", "-u", obj).splitlines()}
        (folder / (exe.name + ".disasm")).write_text(output("otool", "-tvV", obj) + "\n")
        sp.run([*CC, folder / "harness.o", obj, "-o", exe], check=True, timeout=120)
        programs[lang] = exe
    for key in ("old_control","new_control"):
        assert meta["objects"][key]["sha256"] == meta["objects"]["clust"]["sha256"]
    assert not meta["objects"]["clust"]["undefined"]
    return programs, meta


def execute(exe, seed, n):
    sample, status, out, err = run([exe, str(seed), str(n)])
    assert status == 0 and not err, (exe, err)
    answer, ns = map(int, out.split())
    return answer, ns, sample[1]


def verify(kind, programs):
    cases = [(seed,n) for seed in SEEDS for n in SIZES]
    payload = "".join(f"{seed} {n}\n" for seed,n in cases).encode()
    expected = [oracle(kind,*case) for case in cases]
    for lang, exe in programs.items():
        answers = list(map(int, sp.check_output([exe], input=payload).split()))
        assert len(answers) == len(cases)
        for case, got, want in zip(cases, answers, expected):
            assert got == want, (kind, lang, case, got, want)


def compiler_cost(kind, folder, size):
    paths = [(WORK/"micro"/(kind+"-control.cl"), tag) for tag in ("old","new")]
    paths.append((HERE/(kind+".cl"),"new"))
    # Use the same input path for all variants.
    src = folder / "input.cl"
    forms = [path.read_text() for path, _ in paths]
    data = {}
    for edit in (False, True):
        for action in ("check", "emit-llvm", "build"):
            group = {}
            n = min(size, 10) if action == "build" else size
            for i in range(-1,n):
                for k in ((0,1,2) if i%2 else (2,1,0)):
                    tag = paths[k][1]
                    key = ("old_control","new_control","clust")[k]
                    source = forms[k]
                    if edit:
                        source = source.replace("var n = rounds;", "var n = rounds ^ 1;")
                        assert source != forms[k]
                    src.write_text(source)
                    if action == "build":
                        obj = folder/"input.o"
                        obj.unlink(missing_ok=True)
                        sample, status, _, err = run([WORK/tag/"clust","build",src,*FLAGS,
                                                     "--emit=object","-o",obj])
                        assert not status and obj.exists(), err
                        if i < 0:
                            group[key] = dict(obj=digest(obj), samples=[])
                    else:
                        sample, result, err = compile_one(src,None,tag,action)
                        assert not result[0], err
                        if i < 0:
                            counts, observed, _ = compile_one(src,None,tag,action,True)
                            assert observed == result and bool(counts[4]) == (k==2), (key, counts)
                            group[key] = dict(alloc=counts, samples=[])
                    if i >= 0:
                        group[key]["samples"].append(sample)
            if action == "build":
                assert len({r["obj"] for r in group.values()}) == 1
            data[action+("-edited" if edit else "")] = group
    return data


def measure(kind, programs, args, data):
    # Rotate first position equally often. Alternate the order on successive blocks.
    warmup = 5
    rng = random.Random(20261219)
    for i in range(-warmup, args.samples):
        seed = rng.getrandbits(64)
        n = args.rounds + (i % 8)
        order = list(VARIANTS)
        if (i // 5) % 2:
            order.reverse()
        offset = i % 5
        order = order[offset:] + order[:offset]
        answers = {}
        elapsed = {}
        rss = {}
        for lang in order:
            answers[lang], elapsed[lang], rss[lang] = execute(programs[lang], seed, n)
        if len(set(answers.values())) != 1:
            raise RuntimeError(f"{kind} seed={seed} n={n}: {answers}")
        if i >= 0:
            data.append(dict(sample=i, kind=kind, seed=str(seed), rounds=n,
                             answer=str(answers["clust"]), order=order, ns=elapsed, rss=rss))


def summarize(rows):
    results = {}
    for kind in KINDS:
        group = [r for r in rows if r["kind"] == kind]
        results[kind] = {
            "median_ns_per_round": {
                lang: statistics.median(r["ns"][lang] / r["rounds"] for r in group)
                for lang in VARIANTS},
            "paired_clust_time_ratio": {
                lang: statistics.median(r["ns"]["clust"] / r["ns"][lang] for r in group)
                for lang in VARIANTS[1:]}}
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.set_defaults(old=WORK/"old/clust", new=WORK/"new/clust")
    parser.add_argument("--samples", type=int, default=30)
    parser.add_argument("--rounds", type=int, default=60000000)
    parser.add_argument("--out", type=Path, default=WORK / "kernels.json")
    args = parser.parse_args()
    if sys.platform != "darwin" or platform.machine() != "arm64":
        parser.error("Expected native Apple Silicon tools")
    if args.samples < 10 or args.samples % 10 or not (1 <= args.rounds <= MASK - 7):
        parser.error("Use a positive round count and a multiple of ten samples")
    if digest(args.old) == digest(args.new):
        parser.error("The two compiler binaries are identical")
    folder = WORK / "micro"
    folder.mkdir(exist_ok=True, parents=True)
    metadata = dict(cpu=output("rustc","--print","target-cpus").splitlines()[1].strip(),
                    platform=platform.platform(), rust=output("rustc", "-Vv"),
                    clang=output("clang", "--version"), old_sha256=digest(args.old),
                    new_sha256=digest(args.new), checked_per_kernel=len(SEEDS) * len(SIZES),
                    sources={f: digest(HERE/f) for f in ("harness.c", "kernels.rs", "kernels.S")})
    sp.run([*CC, "-c", HERE / "harness.c", "-o", folder / "harness.o"], check=True)
    cases = {}
    for kind in KINDS:
        cases[kind], metadata[kind] = build(kind, folder, args)
        verify(kind, cases[kind])
        print(f"Verified {kind}", flush=True)
    rows = []
    for kind in KINDS:
        measure(kind, cases[kind], args, rows)
        metadata[kind]["compiler"] = compiler_cost(kind,folder,args.samples)
    result = dict(metadata=metadata, summary=summarize(rows), samples=rows)
    args.out.parent.mkdir(exist_ok=True, parents=True)
    args.out.write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result["summary"], indent=2))


if __name__ == "__main__":
    main()
