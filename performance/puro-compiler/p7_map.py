"""Export post-ABI MIR in a disposable Rust build. Pin exact C8 code generation."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

import lab
import c9_measure as c

ROOT = lab.OUT / "p7"
TRACE = lab.HERE / "oracle/p7_map.rs"


def freeze():
    boot = c.c8_bootstrap.verified(c.BOOT)
    control = c.read(lab.HERE / "checkpoints/c8/build.json")
    for field in ("host", "runtime", "sources", "flags", "reference"):
        assert boot[field] == control[field], field
    for name in (c.ON, c.OFF):
        for key in ("binary", "ir"):
            assert boot["stages"][name][key] == control["stages"][name][key]
    return boot


def build():
    ROOT.mkdir(parents=True, exist_ok=True)
    boot = freeze()
    with tempfile.TemporaryDirectory(dir=ROOT) as folder:
        root = Path(folder)
        for file in ("Cargo.toml", "Cargo.lock"):
            shutil.copyfile(lab.ROOT/file, root/file)
        for folder in ("compiler", "cli", "stdlib", "runtime", "lsp"):
            shutil.copytree(lab.ROOT/folder, root/folder, ignore=shutil.ignore_patterns("vscode", "target"))
        llvm = root/"compiler/core/src/llvm.rs"
        shutil.copyfile(TRACE, llvm.parent/"llvm/p7_map.rs")
        src = llvm.read_text()
        anchor = "    // Connect actual call sites only after copy-in/out and guard insertion."
        assert src.count(anchor) == 1
        llvm.write_text(src.replace("mod body;", "mod body;\nmod p7_map;").replace(
            anchor, "    p7_map::export(program, sources);\n"+anchor))
        cargo = ROOT/"cargo"
        subprocess.run(["cargo", "build", "--release", "--offline", "--locked", "-j", "4", "-p", "clust"],
                       env=dict(os.environ, CARGO_TARGET_DIR=str(cargo)), cwd=root, check=True)
    with tempfile.TemporaryDirectory(dir=ROOT) as folder:
        mapping = Path(folder)/"mir.tsv"
        env = dict(c.env("optimize"), PATH=str(c.BOOT/"no-external-tools"), P7_BLOCKS=str(mapping))
        print("Exporting compiler MIR", flush=True)
        cmd = [cargo/"release/clust", "emit-llvm", c.BOOT/"clust/driver.cl", *boot["flags"]]
        with tempfile.TemporaryFile(dir=ROOT) as ir:
            subprocess.run(cmd, env=env, stdout=ir, cwd=c.BOOT, timeout=1200, check=True)
            ir.seek(0)
            import hashlib
            digest = hashlib.sha256()
            for chunk in iter(lambda: ir.read(1024*1024), b""):
                digest.update(chunk)
            assert digest.hexdigest() == boot["stages"][c.ON]["ir"]
        assert freeze() == boot
        mapping.replace(ROOT/"mir.tsv")
        receipt = dict(exporter=lab.sha(TRACE), map=c.digest(ROOT/"mir.tsv"),
                       ir=digest.hexdigest(), c8=lab.sha(c.BOOT/"build.json"))
        c.save(ROOT/"mapping.json", receipt)
        print(receipt)


if __name__ == "__main__":
    with c.lock():
        build()
