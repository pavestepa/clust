"""Exercise the low-level IR writer without replacing the C5 file driver."""
from pathlib import Path
import re
import shutil
import tempfile

import lab


def main():
    root = lab.HERE / "clust"
    modules = re.findall(r"^mod [a-zA-Z0-9_]+;", (root / "driver.cl").read_text(), re.M)
    assert modules and "mod loader;" in modules
    with tempfile.TemporaryDirectory(dir=lab.OUT) as tmp:
        folder = Path(tmp)
        for file in root.glob("*.cl"):
            shutil.copyfile(file, folder / file.name)
        source = folder / "ir_smoke.cl"
        body = source.read_text()
        source.write_text("\n".join(m for m in modules if m not in body.splitlines()) + "\n" + body)
        streams = []
        for mode in ("off", "optimize"):
            writer = folder / ("writer-" + mode)
            args = [source, "--release", "--overflow-checks=on"]
            ir = lab.run([lab.HOST, "emit-llvm", *args], mode=mode, timeout=420)
            assert ir.returncode == 0 and ir.stdout, ir.stderr[:2048]
            build = lab.run(["clang", "-x", "ir", "-O3", "-", "-o", writer],
                            data=ir.stdout, timeout=420)
            assert build.returncode == 0 and writer.exists(), build.stderr[:2048]
            emitted = lab.run([writer], mode=mode)
            assert emitted.returncode == 0 and not emitted.stderr, emitted.stderr[:2048]
            assert emitted.stdout.count(b"declare { i32, i1 } @llvm.sadd.with.overflow.i32") == 1
            streams.append(emitted.stdout)
            binary = folder / ("generated-" + mode)
            link = lab.run(["clang", "-O2", "-x", "ir", "-", "-o", binary], data=emitted.stdout)
            assert link.returncode == 0, link.stderr[:2048]
            result = lab.run([binary])
            assert (result.returncode, result.stdout, result.stderr) == (0, b"42\na\x00b\n", b"")
        assert streams[0] == streams[1]
        print("Both writers produced the same runnable LLVM module", lab.digest(streams[0]))


if __name__ == "__main__":
    main()
