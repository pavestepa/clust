"""Repeat the final Clust comparisons without a long-running external control."""
from pathlib import Path
import json
from statistics import median

from model_study import OUT, bench, digest, name, paired, todo, write


def main():
    if not __debug__:
        raise RuntimeError("Enable Python assertions")
    info = json.loads((OUT / "build.json").read_text())
    reference = json.loads((OUT / "u13.json").read_text())
    assert reference["build"] == digest(OUT / "build.json")
    info["response_sha256"] = reference["response_sha256"]
    assert info["input_sha256"] == digest(OUT / "input.http")
    variants = ["u13", "flat-u13", "m10", "u12", "flat-puro", "puro"]
    for mode in variants:
        binary = name("todo", mode)
        assert info["binaries"][binary] == digest(OUT / binary)
    _, expected = bench.corpus(4096)
    groups = {mode: [] for mode in variants}
    for r in range(241):
        order = variants if (r // len(variants)) % 2 == 0 else variants[::-1]
        offset = r % len(variants)
        for pos, mode in enumerate(order[offset:] + order[:offset]):
            sample = todo(mode, info, expected, r == 0)
            if r:
                groups[mode].append(dict(round=r, position=pos, **sample))
    for group in groups.values():
        for pos in range(len(variants)):
            assert sum(s["position"] == pos for s in group) == 40
    rates = {mode: round(len(expected) * 1e9 / median(x["ns"] for x in group))
             for mode, group in groups.items()}
    ratios = {mode: paired(groups[mode], groups["u13"]) for mode in variants if mode != "u13"}
    write(OUT / "confirmation.json", dict(build=reference["build"], runner=digest(Path(__file__)),
                                         requests=len(expected), median_rps=rates, samples=groups,
                                         u13_over_reference=ratios))
    print(rates)
    print(ratios)


if __name__ == "__main__":
    main()
