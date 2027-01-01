"""Recheck M15 on the same binaries with all launch orders equally represented."""
import argparse
import itertools
import json
import random
from pathlib import Path
from statistics import median

from field_study import batch, bench, paired, sha


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=bench.ROOT / "target/todo-writeback-study")
    args = parser.parse_args()
    if not __debug__:
        raise SystemExit("Enable assertions")
    out = args.out.resolve()
    study = out / "results.json"
    first = json.loads(study.read_text())
    names = list(first["modes"])
    assert set(names) == {"baseline", "previous", "automatic", "current", "flat"}
    assert first["modes"]["automatic"] == ["old-api", "15"]
    payload, expected = bench.corpus(4096)
    src, dst = out / "input.http", out / "confirm.http"
    assert sha(src) == first["input_sha256"] == batch.digest(payload)
    envs = {}
    for name in names:
        assert sha(out / name) == first["binaries"][name]["sha256"]
        envs[name] = dict(batch.ENV, CLUST_PURO_MODELS=first["modes"][name][1])
    seed = 1501
    rng = random.Random(seed)
    orders = list(itertools.permutations(names))
    schedule = [names]
    for _ in range(4):
        rng.shuffle(orders)
        schedule.extend(orders)
    groups = {name: [] for name in names}
    for r, order in enumerate(schedule):
        for position, name in enumerate(order):
            with src.open("rb") as stream, dst.open("wb") as reply:
                ms, rss = bench.timed([out / name], envs[name], stream, reply)
            data = dst.read_bytes()
            if not r:
                bench.validate(data, expected)
            assert first["response_sha256"] == batch.digest(data)
            if r:
                groups[name].append(dict(round=r, position=position, ns=round(ms * 1e6), peak_rss_bytes=rss))
    report = dict(study=sha(study), runner=sha(Path(__file__)), seed=seed, cycles=4, samples=groups,
                  median_rps={name: round(len(expected)*1e9/median(row["ns"] for row in rows))
                              for name, rows in groups.items()},
                  automatic_over={name: paired(rows, groups["automatic"])
                                  for name, rows in groups.items() if name != "automatic"},
                  previous_over_flat=paired(groups["flat"], groups["previous"]),
                  current_over_flat=paired(groups["flat"], groups["current"]))
    (out / "confirmation.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps({key: value for key, value in report.items() if key != "samples"}, indent=2))


if __name__ == "__main__":
    main()
