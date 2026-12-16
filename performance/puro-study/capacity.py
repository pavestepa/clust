"""Stress the difference between an upper bound and a proven output count."""
import json
from pathlib import Path
import random
from statistics import median
import tempfile

from study import BASE, ENV, FLAGS, HERE, OUT, command, compiler, measure, schedule
from study import sha, storage, toolchains


def policies():
    body = (HERE / "filter.cl").read_text()
    tag = "// RESERVATION"
    predicate = body[body.index("    while i <"):body.index("    var total:")]
    count = predicate.replace("rows.push((seed,seed + (i as u64)));", "n += 1;")
    assert count != predicate and tag in body
    replay = "var n: usize = 0;\n" + count + "    rows.reserve(n);\n    seed = 81; i = 0;"
    return dict(grow=body, upper=body.replace(tag, "rows.reserve(524288);"),
                recount=body.replace(tag, replay))


def oracle(limit):
    seed, count, total = 81, 0, 0
    for i in range(524288):
        seed = (seed * 1664525 + 1013904223) & 4294967295
        if seed & 127 < limit:
            count += 1
            total += 2 * seed + i
    return count, f"{count}\n{total}\n".encode()


def main():
    if not __debug__:
        raise SystemExit("Assertions must be enabled")
    OUT.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        d = Path(tmp)
        probe = toolchains(d)
        cli, env = compiler(d, "prototype")
        sources = {}
        for mode, body in policies().items():
            src = d / (mode + ".cl")
            src.write_text(body)
            command([cli, "build", src, *FLAGS, "-o", d / mode], env=env)
            sources[mode] = src
        report = dict(base=BASE, patch=sha(HERE / "prototype.patch"), compiler=sha(cli),
                      sources={k: sha(v) for k, v in sources.items()}, cases=[])
        for limit in (0, 1, 80, 128):
            count, output = oracle(limit)
            data = bytes([limit])
            samples = {}
            for mode, src in sources.items():
                stats = storage(d, src, "prototype", probe, output, data=data)
                capacity = 1 << (count - 1).bit_length() if count else 0
                expected = dict(grow=capacity, upper=524288, recount=count)
                assert stats["peak"] == 16 * expected[mode], (limit, mode, stats)
                samples[mode] = dict(storage=stats, run=[])
            for i, pos, mode in schedule(list(samples), 24, random.Random(3055)):
                value = measure([d / mode], ENV, data, output)
                if i:
                    samples[mode]["run"].append([*value, pos])
            report["cases"].append(dict(limit=limit, count=count, stdout=output.decode(),
                                        samples=samples))
            for mode, item in samples.items():
                print(count, mode, item["storage"]["peak"],
                      round(median(x[0] for x in item["run"]), 3),
                      round(median(x[1] for x in item["run"]) / 2**20, 2), flush=True)
        (OUT / "capacity.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
