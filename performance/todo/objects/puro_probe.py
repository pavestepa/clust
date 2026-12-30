"""Count selected model guard outcomes separately from timed builds. Use a single owner."""
import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess as sp
import sys

import puro

LABELS = ["read", "original", "copy", "compare", "change", "alloc", "reuse",
          "publish", "import", "test_bool", "write_bool", "forward", "bind", "assign", "spill",
          "release", "vector_alloc", "slots.found", "slots.release", "slots.fallback",
          "digits.finish", "digits.slow"]
WORK = puro.OUT / "counts"
C_SOURCE = r"""
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static uint64_t counts[32];
void model_event(int32_t n) { counts[n]++; }
__attribute__((destructor)) static void save(void) {
    FILE *f = fopen(getenv("PURO_COUNT_FILE"), "w");
    if (!f) abort();
    for (int i = 0; i < 32; ++i) fprintf(f, "%llu\n", (unsigned long long)counts[i]);
    fclose(f);
}
"""


def mark(ir):
    def event(key):
        return f"  call void @model_event(i32 {LABELS.index(key)})"

    lines = ["declare void @model_event(i32)"]
    for line in ir.splitlines():
        if re.search(r"br i1 .*label %model.write\d+,", line):
            lines.append(event("test_bool"))
        lines.append(line)
        if line.startswith("model.") and line.endswith(":"):
            key = line[6:-1]
            if key.startswith("write"):
                key = "write_bool"
            if key in LABELS:
                if key == "publish":  # An LLVM phi must be first in its block.
                    continue
                lines.append(event(key))
        elif line.startswith("  store { ptr, i64, i64 } %model.value,"):
            lines.append(event("publish"))
        elif line.endswith(":") and line[:-1] in ("slots.found", "slots.release", "slots.fallback", "digits.slow"):
            lines.append(event(line[:-1]))
        elif line.startswith("  store i64 %digits.total,"):
            lines.append(event("digits.finish"))
        elif line == "loan.append:":
            lines.append(event("forward"))
        elif re.fullmatch(r"scope.bind[0-9]+:", line):
            lines.append(event("bind"))
        elif line in ("scope.assign:", "scope.spill:", "scope.done:"):
            lines.append(event({"scope.assign:": "assign", "scope.spill:": "spill",
                                "scope.done:": "release"}[line]))
        elif "call ptr @realloc(" in line:
            lines.append(event("vector_alloc"))
    return "\n".join(lines) + "\n"


def read(path):
    counts = dict(zip(LABELS, map(int, path.read_text().splitlines())))
    assert counts["change"] == counts["publish"]
    assert counts["publish"] == counts["alloc"] + counts["reuse"]
    counts["unchanged"] = counts["copy"] - counts["change"]
    counts["skip_bool"] = counts["test_bool"] - counts["write_bool"]
    assert min(counts.values()) >= 0
    return counts


def main(stage):
    global WORK
    if stage >= 6:
        WORK = puro.OUT / f"counts-m{stage}"
    if not __debug__:
        raise RuntimeError("Enable assertions")
    ref = json.loads((puro.OUT / f"m{stage}/results.json").read_text())
    assert puro.digest(puro.batch.bench.COMPILER) == ref["compiler"]
    WORK.mkdir(parents=True, exist_ok=True)
    helper = WORK / "events.c"
    helper.write_text(C_SOURCE)
    counts = WORK / "events.txt"
    app = puro.OUT / f"m{stage}/batch"
    ir = WORK / "collection.ll"
    ir.write_text(mark((app / "candidate.ll").read_text()))
    exe = WORK / "collection"
    sp.run([*puro.batch.bench.CLANG, ir, helper, app / "transport.o", "-o", exe], check=True)
    payload = (app / "input.http").read_bytes()
    reply = sp.check_output([exe], input=payload, env=dict(puro.batch.ENV, PURO_COUNT_FILE=str(counts)))
    assert puro.batch.digest(reply) == ref["batch"]["response_sha256"]
    report = dict(collection=read(counts), collection_requests=ref["batch"]["requests"])
    if stage >= 7:
        row = report["collection"]
        assert row["vector_alloc"] == ref["batch"]["allocations"]["candidate"]["calls"]
        assert row["slots.found"] == row["slots.release"]
        assert (row["slots.found"] > 0) == (stage >= 10)
        assert (row["digits.finish"] > 0) == (stage >= 9)
    counts.unlink()

    port = puro.compare.PORT
    sys.path.insert(0, str(port / "checkout/performance/todo/owner_study/equal"))
    import check
    import build as lab
    from split import run

    obj, = (port / "backend-comparison/pairs/release/build").glob("**/out/nativePuro.o")
    lab.ARCHIVE = puro.BASE / "native.a"
    assert puro.digest(obj) == ref["handler"] and puro.digest(lab.ARCHIVE) == ref["runtime"]
    # Reuse the P0 staging and linking code, instrument only its compiler output.
    wrapper = WORK / "counter"
    wrapper.write_text(f"#!{sys.executable}\nimport runpy, sys\n"
                       f"sys.path.insert(0, {str(Path(__file__).resolve().parent)!r})\n"
                       f"runpy.run_path({str(Path(__file__).resolve())!r}, run_name='__main__')\n")
    wrapper.chmod(0o700)
    lab.COMPILER = wrapper
    lab.bench.ENV.update(CLUST_PURO_MODELS=str(stage), CLUST_STREAM_OWNERS="1",
                         CLUST_IO_BACKEND="kqueue", PURO_COUNT_FILE=str(counts))
    shutil.copy2(puro.BASE / "split-client", WORK / "split-client")
    server = lab.compile_server(WORK, obj, "point", platform=C_SOURCE,
                                server=puro.compare.point_source(lab.HOST))
    row = run(WORK, server, ref["connections"], ref["cycles"], ref["generators"],
              variant="clust-runtime", probe=lambda pid: check.threads(pid, 1))
    report.update(point=read(counts), point_requests=row["requests"])
    text = json.dumps(report, indent=2) + "\n"
    (WORK / "counts.json").write_text(text)
    print(text)


if __name__ == "__main__":
    if sys.argv[1:2] == ["emit-llvm"]:
        print(mark(sp.check_output([puro.batch.bench.COMPILER, *sys.argv[1:]], text=True)))
    else:
        parser = argparse.ArgumentParser(description=__doc__)
        parser.add_argument("--stage", type=int, choices=range(5, 11), default=5)
        main(parser.parse_args().stage)
