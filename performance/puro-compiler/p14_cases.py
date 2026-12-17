"""Independent, matched clean and edited application inputs for P14."""
from datetime import date
from functools import lru_cache
import runpy

import lab
from p14_calibrate import SRC, group

FRESH = ("calendar", "intervals", "postfix", "runs")
PARITY = ("distance", "histogram", "radix", "sieve")
NAMES = FRESH + PARITY + ("logquery",)
PERF = lab.ROOT / "performance"
ORACLE = PERF / "parity/oracles.py"
ORACLES = runpy.run_path(str(ORACLE))["CASES"]
EDITS = {
    "calendar": ("weekday < 5", "weekday < 6"),
    "intervals": ("seed * 101", "seed * 107"),
    "postfix": ("a + b", "a + b + 1"),
    "runs": (" - 2", " - 1"),
    "distance": ("113", "129"),
    "histogram": ("517", "563"),
    "radix": ("1009", "1031"),
    "sieve": ("1009", "1031"),
    "logquery": ("ms >= 1000", "ms >= 900"),
}


def key(name, edited):
    return name + ("-edit" if edited else "-clean")


def source(name, ext, edited):
    path = (SRC / name if name in FRESH else PERF / "parity" / name
            if name in PARITY else PERF / "logquery/main").with_suffix("." + ext)
    text = path.read_text()
    if edited:
        before, after = EDITS[name]
        assert text.count(before) == 1, (name, ext, before)
        text = text.replace(before, after)
    return text.encode()


@lru_cache(None)
def answers(name, edited):
    if name in PARITY:
        fn, sizes, _ = ORACLES[name]
        n = int(EDITS[name][edited])
        return [(b"\x01", fn(n)), (b"\x00", fn(sizes[0]))]
    if name == "intervals":
        covered = set()
        for i in range(37 * (107 if edited else 101)):
            left = 6 * i + (37 + i) % 4
            covered.update(range(left, left + (i*7 + 37) % 17 + 1))
        return [(bytes([37]), [len(covered)]), (b"\x00", [0])]
    if name == "calendar":
        days = (date(2028, 1, 1) - date(1900, 1, 1)).days
        return [(bytes([128]), [sum(i % 7 < 5 + edited for i in range(days))]), (b"\x00", [0])]
    if name == "runs":
        return [(b"aaaabbbbbccddde", [9 if edited else 6]), (b"", [0]), (b"\x00"*4, [3 if edited else 2])]
    if name == "postfix":
        return [(b"23+4*9-", [15 if edited else 11]), (b"7*", [-1]), (b"8", [8])]
    assert name == "logquery"
    request = b"api\t200\t950\t20\tready\nbad\njob\t501\t21\t9\tproblem"
    totals = [1, 1, 20, 950, 0, 0, 0, 1, 0] + [0]*8 + [1, 9, 21, 1, 1, 0, 0, 0]
    totals += [2, 971, 950 ^ 21] if edited else [1, 21, 21]
    return [(request, totals), (b"", [0]*28)]


def task(name, edited):
    text = source(name, "cl", edited)
    tests = [dict(data=msg.hex(), output=lab.digest(("\n".join(map(str, result)) + "\n").encode()))
             for msg, result in answers(name, edited)]
    return dict(name=name, edited=edited, family="new" if name in FRESH else "existing",
                bucket=group(text), cl=lab.digest(text), rs=lab.digest(source(name, "rs", edited)),
                change=list(EDITS[name]), tests=tests)


def suite():
    rows = {key(name, edit): task(name, edit) for name in NAMES for edit in (False, True)}
    for name in NAMES:
        a, b = [rows[key(name, edit)] for edit in (False, True)]
        assert all(a[k] != b[k] for k in ("cl", "rs", "tests"))
        assert a["tests"][0]["data"] == b["tests"][0]["data"]
        assert a["tests"][0]["output"] != b["tests"][0]["output"]
    return rows
