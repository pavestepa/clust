"""Differential tests for the iterative interprocedural solver."""
from pathlib import Path
import random
import struct
import subprocess
import sys

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import lab

DEST = lab.OUT / "graph-check"
SOURCE = HERE.parent / "clust"
REFERENCE = lab.ROOT / "compiler/rust/core/src/mir/calls.rs"


def request(rows, kind=0, budget=8):
    result = bytearray(struct.pack("<BBH", kind, budget, len(rows)))
    for row in rows:
        result.extend(struct.pack(f"<{1+len(row)}H", len(row), *row))
    return bytes(result)


def cases():
    # An independent reachability oracle catches errors shared by both ports.
    data = bytearray()
    for mask in range(65536):
        data.extend(request([[j for j in range(4) if mask & (1 << (i*4+j))]
                             for i in range(4)]))
    yield "exhaustive", 65536, bytes(data)
    for n in (600, 1024, 16384):
        yield f"chain_{n}", 1, request([[i+1] for i in range(n-1)]+[[]], 1, 0)
    special = [request([]), request([[0]], 2), request([[1], [0]], 2, 0),
               request([[1, 2, 1], [3], [3], [1, 4], [], [5]]), request([[1]]),
               request([[], [0, 3]]), request([[1], [0]], 0, 1)]
    yield "limits_and_duplicates", len(special), b"".join(special)
    rng = random.Random(21793)
    data = bytearray()
    for _ in range(512):
        n = rng.randrange(1, 65)
        rows = [[rng.randrange(n) for _ in range(rng.randrange(9))] for i in range(n)]
        data.extend(request(rows, budget=rng.randrange(24)))
    yield "random", 512, bytes(data)


def independent(name, output):
    if name.startswith("chain_"):
        n = int(name.split("_")[1])
        assert output == struct.pack("<BQ", 0, n) + b"".join(
            struct.pack("<QB", n-i, 1) for i in range(n))
    if name != "exhaustive":
        return
    assert len(output) == 65536*45
    for mask in range(65536):
        rows = [(1 << i) | ((mask >> (i*4)) & 15) for i in range(4)]
        for via in range(4):
            for src in range(4):
                if rows[src] & (1 << via):
                    rows[src] |= rows[via]
        offset = 45*mask
        assert output[offset] == 0
        for i, row in enumerate(rows):
            assert struct.unpack_from("<QB", output, offset+9+9*i) == (row, bool(row & 8))


def main():
    DEST.mkdir(exist_ok=True)
    source = REFERENCE.read_text()
    # Only the graph solver depends on no MIR types. Keep it byte-for-byte.
    impl = source[source.index("fn reverse("):source.index("#[cfg(test)]")]
    rust = DEST / "calls.rs"
    rust.write_text("mod solver {\n" + impl + "}\nuse solver::{propagate, solve};\n" +
                    (HERE / "calls.rs").read_text())
    oracle = DEST / "oracle"
    subprocess.run(["rustc", "--edition=2021", "-O", rust, "-o", oracle], check=True)
    report = dict(reference=lab.sha(REFERENCE), oracle=lab.sha(oracle), host=lab.sha(lab.HOST),
                  sources={s: lab.sha(SOURCE/s) for s in ("calls.cl", "graph_probe.cl", "transport.cl")},
                  cases={}, modes={})
    expected = {}
    for name, count, data in cases():
        result = lab.run([oracle], data=data)
        assert not result.returncode and not result.stderr
        independent(name, result.stdout)
        expected[name] = data, result.stdout
        report["cases"][name] = dict(count=count, input=lab.digest(data), output=lab.digest(result.stdout))
    for mode in ("off", "optimize"):
        exe = DEST / mode
        result = lab.run([lab.HOST, "build", SOURCE/"graph_probe.cl", "--release",
                          "--overflow-checks=on", "-o", exe], mode=mode)
        assert result.returncode == 0, result.stderr
        report["modes"][mode] = lab.sha(exe)
        for name, (data, output) in expected.items():
            actual = lab.run([exe], data=data, mode=mode)
            assert (actual.returncode, actual.stdout, actual.stderr) == (0, output, b""), (
                mode, name, actual.returncode, actual.stderr[:200], len(output), len(actual.stdout))
            print(mode, name, report["cases"][name]["count"])
    lab.save_json(DEST/"report.json", report)


if __name__ == "__main__":
    main()
