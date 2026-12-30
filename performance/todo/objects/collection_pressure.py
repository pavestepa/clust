"""Recheck M10 with more live rows than slots, separating point routes from list work."""
import json
from pathlib import Path
import shutil
import subprocess as sp
from statistics import median

import puro_probe
import batch

BASE = batch.bench.ROOT / "target/todo-puro"
OUT = BASE / "pressure"


def corpus(live):
    assert 4096 % live == 0
    frames, expected = [], []

    def add(method, path, status, result, data=None):
        body = b"" if data is None else json.dumps(
            data, ensure_ascii=False, separators=(",", ":")).encode()
        frames.append(batch.bench.frame(method, "/todos" + path, body))
        expected.append((status, result))

    for start in range(1, 4097, live):
        for i in range(start, start + live):
            title = 'Task "A" 🌍 ' + str(i) + "x" * (i % 80)
            row = dict(id=i, title=title, done=False)
            add("POST", "", 201, row, dict(title=title))
            add("GET", f"/{i}", 200, row)
            row = dict(row, done=True)
            add("PATCH", f"/{i}", 200, row, dict(done=True))
            add("PATCH", f"/{i}", 200, dict(row, title="updated"), dict(title="updated"))
        for i in range(start, start + live):
            add("DELETE", f"/{i}", 200, None)
    return b"".join(frames), expected


def main():
    if not __debug__:
        raise RuntimeError("Enable assertions")
    OUT.mkdir(exist_ok=True)
    ref = json.loads((BASE / "m10/results.json").read_text())["batch"]
    names = ["m6", "m9", "candidate", "flat_current"]
    batch.OUT = OUT
    shutil.copy2(BASE / "m10/batch/transport.o", OUT / "transport.o")
    for name in names:
        for ext in ("", ".ll"):
            shutil.copy2(BASE / "m10/batch" / (name + ext), OUT / (name + ext))
        assert batch.digest((OUT / name).read_bytes()) == ref["files"][name]
    probe = BASE / "counts-m10/collection"
    report = []
    for live in (16, 256, 4096):
        payload, expected = corpus(live)
        src = OUT / "requests.http"
        src.write_bytes(payload)
        counts = OUT / "counts.txt"
        response = sp.check_output([probe], input=payload, env=dict(batch.ENV, PURO_COUNT_FILE=str(counts)))
        batch.bench.validate(response, expected)
        counters = puro_probe.read(counts)
        assert counters["slots.found"] == counters["slots.release"] == 4096 // live * min(live, 64)
        assert counters["slots.found"] + counters["slots.fallback"] == 4096
        data = dict(live=live, requests=len(expected), counts=counters, samples=[],
                    input_sha256=batch.digest(payload), response_sha256=batch.digest(response))
        data["allocations"] = {name: batch.allocations(name, payload, expected) for name in names}
        dst = OUT / "response.http"
        for turn in range(49):
            pos = turn % len(names)
            for name in names[pos:] + names[:pos]:
                with src.open("rb") as f, dst.open("wb") as g:
                    t, rss = batch.bench.timed([OUT / name], batch.ENV, f, g)
                assert batch.digest(dst.read_bytes()) == data["response_sha256"]
                if turn:
                    data["samples"].append(dict(round=turn, mode=name, elapsed_ms=t, peak_rss_bytes=rss,
                                                rps=round(len(expected)*1000/t)))
        report.append(data)
        print(live, {n: median(r["rps"] for r in data["samples"] if r["mode"] == n) for n in names})
    (OUT / "pressure.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
