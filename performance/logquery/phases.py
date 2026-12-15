"""Diagnose checked LogQuery build times after running measure.py."""
import json
import re
from statistics import median
import subprocess as sp
from time import perf_counter_ns

from measure import CLUST, ENV, OUT, PREVIOUS, digest, rotate


def timings(log):
    scale = {"s": 1000, "ms": 1, "µs": 0.001, "ns": 0.000001}
    values = {}
    for line in log.decode().splitlines():
        match = re.fullmatch(r"Clust compiler: +(.+?) ([0-9.]+)(s|ms|µs|ns)", line)
        if match:
            name, number, unit = match.groups()
            values[name] = values.get(name, 0) + float(number) * scale[unit]
    return {name: round(ms, 5) for name, ms in values.items()}


def main():
    report = json.loads((OUT / "samples.json").read_text())
    source = OUT / "checked.cl"
    expected = ("\n".join(report["cases"]["checked"]["rust"]["stdout"]) + "\n").encode()
    records = {mode: [] for mode in ("off", "analyze", "optimize", "previous")}
    for iteration in range(13):
        for mode in rotate(list(records), iteration):
            compiler = PREVIOUS / "target/release/clust" if mode == "previous" else CLUST
            env = dict(ENV, CLUST_PURO="optimize" if mode == "previous" else mode,
                       CLUST_COMPILER_TIMINGS="1")
            start = perf_counter_ns()
            part = sp.run([compiler, "emit-llvm", source, "--release", "--overflow-checks=on"],
                          capture_output=True, check=True, env=env)
            elapsed = (perf_counter_ns() - start) / 1e6
            label = "off" if mode == "analyze" else mode
            if (OUT / f"checked-{label}.ll").read_bytes() != part.stdout:
                raise RuntimeError(f"LLVM changed for {mode}")
            row = dict(emit_ms=round(elapsed, 4), timers_ms=timings(part.stderr))
            if mode != "analyze":
                output = OUT / ("phases-" + mode)
                output.unlink(missing_ok=True)
                start = perf_counter_ns()
                sp.run(["clang", "-x", "ir", "-O3", "-", "-o", output],
                       input=part.stdout, check=True, capture_output=True, env=env)
                row["clang_ms"] = round((perf_counter_ns() - start) / 1e6, 4)
                if iteration == 0:
                    with (OUT / "events.tsv").open("rb") as data:
                        if sp.check_output([output], stdin=data) != expected:
                            raise RuntimeError(f"Unexpected output for {mode}")
            if iteration:
                records[mode].append(row)
    for mode, samples in records.items():
        print(mode, *(round(median(series), 3) for series in (
            [r["emit_ms"] for r in samples],
            [r["timers_ms"].get("PURO", 0) for r in samples],
            [r["timers_ms"].get("result loans", 0) for r in samples],
            [r.get("clang_ms", 0) for r in samples])))
    results = dict(samples_sha256=digest(OUT / "samples.json"), modes=records)
    (OUT / "phases.json").write_text(json.dumps(results, indent=2) + "\n")


if __name__ == "__main__":
    main()
