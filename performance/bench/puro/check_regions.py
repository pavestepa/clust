"""Cross-check byte consumers and a reused stack table against Python."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import random
import re
import struct
import subprocess as sp
import sys

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1] / "logquery"))
from measure import CLUST, ENV, ROOT, digest


def generate():
    rng = random.Random(13819)
    cases = []
    for n in range(34):
        for start in range(n + 3):
            for value in (0, 128, 255):
                data = bytearray([1] * n)
                for pos in (0, 3, 7, 8, 15, 16, 31):
                    if pos < n:
                        data[pos] = value
                cases.append((bytes(data), start, value))
    for value in range(256):
        for offset in range(8):
            cases.append((bytes([value ^ 1]) * offset + bytes([value]) * 16, 0, value))
    while len(cases) < 8192:
        n = rng.choice([0, 7, 8, 9, 255, 256, 257, 1024, rng.randrange(4096)])
        cases.append((rng.randbytes(n), rng.choice([0, 1, n, 65535, rng.randrange(n + 1)]),
                      rng.randrange(256)))
    payload = bytearray(struct.pack(">H", len(cases)))
    answers = bytearray()
    for data, start, value in cases:
        payload.extend(struct.pack(">HHB", len(data), start, value))
        payload.extend(data)
        found = data.find(value, start)
        for out in (len(data) if found < 0 else found, data.count(value, start), data.count(value)):
            answers.extend(f"{out}\n".encode())
    return bytes(payload), bytes(answers)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--asan", action="store_true")
    args = parser.parse_args()
    work = ROOT / "target/parity/observers"
    work.mkdir(parents=True, exist_ok=True)
    data, expected = generate()
    report = dict(compiler_sha256=digest(CLUST), input_sha256=sha256(data).hexdigest(),
                  stdout_sha256=sha256(expected).hexdigest(), cases=8192, verified=[])
    for mode in ("off", "optimize"):
        for checks in ("on", "off"):
            env = dict(ENV, CLUST_PURO=mode, CLUST_PURO_EXPLAIN="1")
            result = sp.run([CLUST, "emit-llvm", HERE / "observers.cl", "--release",
                             "--overflow-checks=" + checks], env=env, check=True, capture_output=True)
            ir = result.stdout
            if mode == "optimize":
                if b"fallback" in result.stderr or b"rejected physical" in result.stderr:
                    raise RuntimeError(result.stderr[-500:])
                for tag in [b"%puro.stack", b"%bytes.total = phi", b"%bytes.chunk = load"]:
                    if tag not in ir:
                        raise ValueError(f"Missing optimization {tag!r}")
            for sanitized in ([False, True] if args.asan else [False]):
                key = f"{mode}-checks-{checks}" + ("-asan" if sanitized else "")
                flags = ["clang", "-Wno-override-module", "-O3", "-x", "ir", "-"]
                module = ir
                if sanitized:
                    # LLVM needs the attribute even when the driver links ASan.
                    flags.append("-fsanitize=address")
                    module = re.sub(rb"(?m)^(define [^\n]*) \{$", rb"\1 sanitize_address {", ir)
                    probe = sp.check_output([*flags, "-S", "-emit-llvm", "-o", "-"], input=module)
                    if b"call void @__asan_report_" not in probe:
                        raise RuntimeError("The compiler omitted address checks")
                exe = work / key
                sp.run([*flags, "-o", exe], input=module, check=True)
                if sp.check_output([exe], input=data, timeout=60) != expected:
                    raise ValueError(f"Incorrect results from {key}")
                report["verified"].append(key)
                (work / "checks.json").write_text(json.dumps(report, indent=2) + "\n")
                print(key, "ok", flush=True)


if __name__ == "__main__":
    main()
