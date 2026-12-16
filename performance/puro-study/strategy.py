"""Isolate reservation and index arithmetic from field layout, using forced plans."""
import itertools
import json
import random
import statistics
import tempfile
from pathlib import Path

from study import BASE, ENV, FLAGS, HERE, INPUT, OUT, command, compiler, lookup
from study import measure, oracle, schedule, sha, storage, toolchains


def compact(reserve, mask):
    src = lookup(False, False)
    src = src.replace("(u64,u64,u64,u64,u64,u64,u64,u64)", "(u64,u64)")
    src = src.replace("(x,seed,seed ^ x,x * 3,x * 5,seed + 11,seed + x,x + 7)",
                      "(seed,seed + x)")
    src = src.replace("rows.at(j).1 + rows.at(j).6", "rows.at(j).0 + rows.at(j).1")
    if reserve:
        src = src.replace("    var i:", "    rows.reserve(524288);\n    var i:")
    if mask:
        src = src.replace("% rows.len()", "& 524287")
    return src


def prepare(d, probe, lang, reserve, mask, expected):
    label = f"{lang}-{'reserve' if reserve else 'grow'}-{'mask' if mask else 'mod'}"
    dest = d / label
    item = dict(run=[])
    if lang == "rust":
        src = d / (label + ".rs")
        code = (HERE / "reference.rs").read_text().replace("cfg!(tuned)", "cfg!(mask)")
        src.write_text(code)
        cmd = ["rustc", "--edition=2021", "-Copt-level=3", "-Coverflow-checks=yes",
               "-Ccodegen-units=1", "--cfg", "lookup", "--cfg", "compact", src, "-o", dest]
        if reserve:
            cmd.extend(["--cfg", "tuned"])
        if mask:
            cmd.extend(["--cfg", "mask"])
        command(cmd, env=ENV)
    else:
        src = d / (label + ".cl")
        src.write_text(compact(reserve, mask))
        cli, env = compiler(d, "prototype")
        command([cli, "build", src, *FLAGS, "-o", dest], env=env)
        item["storage"] = storage(d, src, "prototype", probe, expected)
        assert item["storage"]["peak"] == 2**23
        assert item["storage"]["vector_requests"] == (1 if reserve else 18)
    item["source"] = sha(src)
    return label, item


def main():
    if not __debug__:
        raise SystemExit("Assertions must be enabled")
    OUT.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        d = Path(tmp)
        probe = toolchains(d)
        expected = oracle()["lookup"]
        samples = dict(prepare(d, probe, lang, reserve, mask, expected)
                       for lang, reserve, mask in itertools.product(
                           ("clust", "rust"), (False, True), (False, True)))
        for i, pos, label in schedule(list(samples), 32, random.Random(60317)):
            value = measure([d / label], ENV, INPUT, expected)
            if i:
                samples[label]["run"].append([*value, pos])
        for label, item in samples.items():
            elapsed = statistics.median(x[0] for x in item["run"])
            rss = statistics.median(x[1] for x in item["run"]) / 2**20
            print(f"{label:23} {elapsed:8.3f} ms  {rss:6.2f} MiB")
        report = dict(base=BASE, patch=sha(HERE / "prototype.patch"),
                      compiler=sha(d / "prototype"), stdout=expected.decode(), samples=samples)
        (OUT / "strategy.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
