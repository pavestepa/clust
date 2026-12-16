"""Refactor the LogQuery alert aggregation and compare the resulting native plans."""
import json
from pathlib import Path
import random
import sys
import tempfile

from study import BASE, ENV, FLAGS, HERE, OUT, ROOT, command, compile_ir, compiler
from study import emit, measure, schedule, sha, toolchains

sys.path.insert(0, str(ROOT / "performance/logquery"))
from measure import corpus, reference, stress


def refactor(text):
    """Extract one forwarding function at each of the two batch reductions."""
    for fn in ("sum", "fingerprint"):
        use = f"{fn}(alerts)"
        assert text.count(use) == 1
        helper = f"fn report_{fn}(rows:Array<u64>):u64 {{return {fn}(rows);}}\n"
        text = text.replace(use, "report_" + use).replace("fn batch(", helper + "fn batch(")
    return text


def main():
    if not __debug__:
        raise SystemExit("Assertions must be enabled")
    OUT.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        d = Path(tmp)
        probe = toolchains(d)
        source = d / "direct.cl"
        rust = d / "reference.rs"
        for path, ext in [(source, "cl"), (rust, "rs")]:
            path.write_bytes(command(["git", "show", f"{BASE}:performance/logquery/main.{ext}"],
                                     cwd=ROOT).stdout)
        helpers = d / "helpers.cl"
        helpers.write_text(refactor(source.read_text()))
        corpus(d / "input", 400000)
        data = (d / "input").read_bytes()
        expected = reference(data, False)
        extra = [(value, reference(value, False)) for value in stress()]
        samples, commands = {}, {}
        for label in ("stock-direct", "prototype-direct", "stock", "prototype", "rust"):
            dest = d / label.replace("stock", "app-stock").replace("prototype", "app-prototype")
            item = samples[label] = dict(build=[], run=[])
            if label == "rust":
                src = rust
                args = ["rustc", "--edition=2021", "-Copt-level=3", "-Coverflow-checks=yes",
                        "-Ccodegen-units=1", src, "-o", dest]
                env = ENV
            else:
                mode = label.split("-")[0]
                src = source if label.endswith("-direct") else helpers
                exe, env = compiler(d, mode)
                args = [exe, "build", src, *FLAGS, "-o", dest]
                ir, plans = emit(d, src, mode)
                streaming = any("streaming reduction" in s for s in plans)
                assert streaming == (label != "stock"), (label, plans)
                with (d / "input").open("rb") as stream:
                    result = command([compile_ir(d, ir, probe)], stdin=stream, env=ENV)
                assert result.stdout == expected
                requests, total, peak, rest = map(int, result.stderr.split())
                assert rest == 0
                item["storage"] = dict(peak=peak, final=rest, requested=total,
                                       vector_requests=requests, decisions=plans)
            item["source"] = sha(src)
            commands[label] = dest, args, env
        rng = random.Random(755)
        for phase, rounds in [("build", 10), ("run", 30)]:
            if phase == "run":
                for dest, _, _ in commands.values():
                    for small, output in extra:
                        assert command([dest], env=ENV, input=small).stdout == output
            for i, pos, label in schedule(list(samples), rounds, rng):
                dest, args, env = commands[label]
                if phase == "build":
                    dest.unlink(missing_ok=True)
                    value = measure(args, env, b"", None)
                else:
                    value = measure([dest], ENV, data, expected)
                if i:
                    samples[label][phase].append([*value, pos])
        result = dict(base=BASE, patch=sha(HERE / "prototype.patch"), input=sha(d / "input"),
                      compiler=sha(d / "prototype"), stdout=expected.decode(),
                      additional_inputs=len(extra), samples=samples)
        (OUT / "application.json").write_text(json.dumps(result, indent=2) + "\n")
        from summarize import show
        show("LogQuery", samples)


if __name__ == "__main__":
    main()
