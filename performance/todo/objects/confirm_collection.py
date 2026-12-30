"""Fresh final comparison of the two flat controls and the application builds."""
from pathlib import Path
import json

import batch

BASE = batch.bench.ROOT / "target/todo-puro/m10"


def main():
    if not __debug__:
        raise RuntimeError("Enable assertions")
    ref = json.loads((BASE / "results.json").read_text())["batch"]
    directory = BASE / "batch"
    names = ("candidate", "flat_current", "m6", "flat")
    for name in names:
        assert batch.digest((directory / name).read_bytes()) == ref["files"][name]
    src = directory / "input.http"
    assert batch.digest(src.read_bytes()) == ref["input_sha256"]
    out = directory / "confirmation.http"
    rows = []
    # Rotate first position and reverse the order every four rounds.
    for turn in range(241):
        order = names if turn % 8 < 4 else names[::-1]
        i = turn % 4
        for position, name in enumerate(order[i:] + order[:i]):
            with src.open("rb") as f, out.open("wb") as g:
                ms, rss = batch.bench.timed([directory / name], batch.ENV, f, g)
            assert batch.digest(out.read_bytes()) == ref["response_sha256"]
            if turn:
                rows.append(dict(round=turn, position=position, mode=name, elapsed_ms=ms,
                                 peak_rss_bytes=rss, rps=round(ref["requests"] * 1000 / ms)))
    (BASE / "confirmation.json").write_text(json.dumps(rows, indent=2) + "\n")


if __name__ == "__main__":
    main()
