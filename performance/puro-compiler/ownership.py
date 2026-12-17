"""Reproduce the Rust host's owning return bug and check native cleanup."""
from pathlib import Path
import tempfile

import lab


def cases():
    root = lab.HERE / "fixtures"
    simple = (root / "owned-return.cl").read_text()
    yield "owner", simple, 2, b""
    yield "copy-class", "[Copy] " + simple, 2, b""
    cleanup = (root / "owned-return-cleanup.cl").read_text()
    yield "success", cleanup, 2, b"11\n1\n"
    yield "unwind", cleanup.replace("counter.value, false", "counter.value, true"), 101, b"11\n2\n"


def main():
    report = dict(base=lab.BASE, control=lab.sha(lab.BIN), host=lab.sha(lab.HOST),
                  runtime=lab.sha(lab.RUNTIME), cases={})
    assert lab.sha(lab.HOST.with_name(lab.RUNTIME.name)) == report["runtime"]
    with tempfile.TemporaryDirectory(dir=lab.OUT) as tmp:
        for name, source, status, output in cases():
            path = Path(tmp) / (name + ".cl")
            path.write_text(source)
            args = [path, "--release", "--overflow-checks=on"]
            row = dict(source=lab.sha(path), modes={})
            report["cases"][name] = row
            for mode in ("off", "optimize"):
                for compiler in (lab.BIN, lab.HOST):
                    checked = lab.run([compiler, "check", *args], mode=mode)
                    assert checked.returncode == 0, (name, mode, checked.stderr)
                control = lab.run([lab.BIN, "emit-llvm", *args], mode=mode)
                assert (control.returncode, control.stdout, control.stderr) == (
                    1, b"", b"E0401: MIR Copy duplicates a non-Copy owner\n"), (name, mode, control.stderr)
                ir = lab.run([lab.HOST, "emit-llvm", *args], mode=mode)
                assert ir.returncode == 0 and ir.stdout, (name, mode, ir.stderr)
                exe = Path(tmp) / (name + "-" + mode)
                build = lab.run([lab.HOST, "build", *args, "-o", exe], mode=mode)
                assert build.returncode == 0 and exe.is_file(), (name, mode, build.stderr)
                run = lab.run([exe], mode=mode)
                error = f"{path}:16:5: Clust panic\n".encode() if status == 101 else b""
                assert (run.returncode, run.stdout, run.stderr) == (status, output, error), (name, mode, run)
                row["modes"][mode] = dict(control=control.stderr.decode().strip(),
                                          ir=lab.digest(ir.stdout), binary=lab.sha(exe),
                                          status=status, stdout=output.decode(),
                                          stderr=error.decode().replace(tmp, "$TMP"))
    lab.save_json(lab.OUT / "ownership.json", report)
    print("Four native return and cleanup cases passed in both modes")


if __name__ == "__main__":
    main()
