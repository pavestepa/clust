"""Compare complete arithmetic, layout and constraint results with C0."""
import itertools
from pathlib import Path
import random
import struct
import subprocess
import sys

HERE = Path(__file__).resolve().parent
SOURCE = HERE.parent / "clust"
sys.path.insert(0, str(HERE.parent))
import lab

DEST = lab.OUT / "primitives"
ORACLE = lab.ORACLE.with_name("puro-semantic-oracle")
SEED = 21793


def integer_cases():
    rng = random.Random(SEED)
    for ty, width in enumerate([8, 16, 32, 64, 128, 64] * 2):
        sign = 1 << (width - 1)
        mask = 2*sign-1
        edges = sorted({0, 1, 2, width-1, width, width+1, sign-1, sign, sign+1, mask-1,
                        mask, (mask+1) % (1 << 128), (1 << 128)-1})
        values = list(itertools.product(edges, repeat=2))
        values += [(rng.getrandbits(128), rng.getrandbits(128)) for _ in range(220)]
        for op in range(16):
            for flag in (0, 1):
                for i, (a, b) in enumerate(values):
                    other = (i % 12) if op in (8, 9, 12) or i % 17 == 4 else ty
                    yield bytes((op, ty, other, flag)) + a.to_bytes(16, "little") + b.to_bytes(16, "little")
        for value in (0., -0., 0.125, -1.75, 255.99, -129., float(sign), -float(sign), float(mask),
                      float("inf"), -float("inf"), float("nan")):
            yield bytes((15, ty, ty, 0)) + struct.pack("<d", value) + bytes(24)


def layout_cases():
    rng = random.Random(SEED)
    largest = (1 << 63)-1
    fields = [(0, 0), (0, 1), (0, 16), (4, 3), (3, 4), (1, 1), (8, 8), (16, 16),
              (largest, 1), (largest+1, 2), (0, largest+1), (largest-7, 8)]
    for (size, align), count in itertools.product(fields, (0, 1, 2, largest, (1 << 64)-1)):
        yield struct.pack("<BHQQQ", 16, 1, size, align, count)
    for op in (17, 18):
        groups = [[], *itertools.product(fields, repeat=2)]
        for _ in range(750):
            values = []
            for _ in range(rng.randrange(12)):
                align = 1 << rng.randrange(0, 10)
                values.append((align*rng.randrange(100), align))
            groups.append(values)
        for group in groups:
            yield struct.pack("<BH", op, len(group)) + b"".join(struct.pack("<QQ", *pair) for pair in group)


def type_layout_cases():
    rng = random.Random(SEED)
    counts = (0, 1, 2, 255, (1 << 60) - 1, (1 << 63) - 1, (1 << 64) - 1)

    def array(element, n):
        return struct.pack("<BQ", 24, n) + element

    def aggregate(fields):
        return struct.pack("<H", len(fields)) + b"".join(fields)

    def tree(depth):
        if not depth or rng.randrange(3) == 0:
            return bytes([rng.randrange(23)])
        tag = rng.randrange(23, 27)
        if tag == 24:
            return array(tree(depth-1), rng.choice(counts))
        if tag == 26:
            fields = [aggregate([tree(depth-1) for _ in range(rng.randrange(4))])
                      for _ in range(rng.randrange(4))]
        else:
            fields = [tree(depth-1) for _ in range(rng.randrange(5))]
        return bytes([tag]) + aggregate(fields)

    for tag in range(23):
        yield bytes([20, tag])
        for count in counts:
            yield bytes([20]) + array(bytes([tag]), count)
    for tag in (23, 25, 26):
        huge = array(bytes([6]), (1 << 63) - 1)
        fields = [huge, bytes([13])]
        if tag == 26:
            fields = [aggregate([huge])]
        yield bytes([20, tag]) + aggregate(fields)
        yield bytes([20, tag]) + aggregate([])
    for _ in range(1800):
        yield bytes([20]) + tree(5)


def storage_cases():
    rng = random.Random(SEED)
    for count in (1, 2, 4, 16, 256):
        for steps in (0, 1, 2, 16, 100, 1024):
            yield struct.pack("<BHH", 19, count, steps) + b"".join(
                struct.pack("<BHH", rng.randrange(3), rng.randrange(count), rng.randrange(count))
                for _ in range(steps))


def differential(binary, cases, mode):
    data = b"".join(cases)
    ref = lab.run([ORACLE], data=data)
    result = lab.run([binary], data=data, mode=mode)
    assert ref.returncode == 0 and not ref.stderr
    if (result.returncode, result.stdout, result.stderr) != (0, ref.stdout, b""):
        if len(cases) > 1:
            mid = len(cases)//2
            differential(binary, cases[:mid], mode)
            differential(binary, cases[mid:], mode)
        (DEST / "mismatch.bin").write_bytes(data)
        raise AssertionError((mode, data[:100].hex(), result.returncode, ref.stdout[:100].hex(),
                              result.stdout[:100].hex(), result.stderr[:200]))
    return dict(count=len(cases), input_sha256=lab.digest(data), output_sha256=lab.digest(ref.stdout))


def main():
    DEST.mkdir(exist_ok=True)
    subprocess.run(["cargo", "build", "--release", "--offline", "--locked",
                    "--target-dir", ORACLE.parent.parent], cwd=HERE/"oracle", check=True)
    report = dict(base=lab.BASE, seed=SEED, host=lab.sha(lab.HOST), oracle=lab.sha(ORACLE),
                  sources={name: lab.sha(SOURCE/name) for name in (
                      "semantic_probe.cl", "integer.cl", "layout.cl", "storage.cl", "type_layout.cl")},
                  modes={})
    for mode in ("off", "optimize"):
        exe = DEST / mode
        exe.unlink(missing_ok=True)
        args = [SOURCE/"semantic_probe.cl", "--release", "--overflow-checks=on"]
        ir = lab.run([lab.HOST, "emit-llvm", *args], mode=mode)
        assert ir.returncode == 0, ir.stderr
        build = lab.run([lab.HOST, "build", *args, "-o", exe], mode=mode)
        assert build.returncode == 0, build.stderr
        row = report["modes"][mode] = dict(ir=lab.digest(ir.stdout), binary=lab.sha(exe))
        for cases in (integer_cases, layout_cases, storage_cases, type_layout_cases):
            row[cases.__name__] = differential(exe, list(cases()), mode)
            print(mode, cases.__name__, row[cases.__name__]["count"])
    lab.save_json(DEST/"report.json", report)


if __name__ == "__main__":
    main()
