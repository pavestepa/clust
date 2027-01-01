"""Test the compiler's M10 storage helpers under concurrent cross-thread handoff."""
import os
from pathlib import Path
import subprocess as sp
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(ROOT / "runtime/clust"))
from check_sanitizers import instrument

EXPORTS = """
define ptr @take_bytes(i64 %n) {
  %p = call ptr @clust.slots.take(i64 %n)
  ret ptr %p
}
define void @drop_bytes(ptr %p) {
  call void @clust.slots.drop(ptr %p)
  ret void
}
define i64 @free_bits() {
  %mask = load atomic i64, ptr @clust.slots.free acquire, align 8
  ret i64 %mask
}
"""


def check(compiler, level, fixture):
    ir = sp.check_output([compiler, "emit-llvm", fixture, "--release", "--overflow-checks=on"],
                         env=dict(os.environ, CLUST_PURO_MODELS=str(level), CLUST_PURO="optimize"), text=True)
    assert ir.count("define i32 @main()") == 1 and "@clust.slots.take" in ir
    code = ir.replace("define i32 @main()", "define i32 @fixture()") + EXPORTS
    with tempfile.TemporaryDirectory() as work:
        for mode, flags in [("address", "address,undefined"), ("thread", "thread")]:
            src = Path(work) / "handoff.ll"
            exe = Path(work) / "handoff"
            src.write_text(instrument(code, mode))
            sp.run(["clang", "-Wno-override-module", "-O1", "-pthread", f"-fsanitize={flags}",
                    "-fno-sanitize-recover=all", src, HERE / "slot_handoff.c", "-o", exe], check=True)
            sp.run([exe], check=True, timeout=60, env=dict(os.environ, TSAN_OPTIONS="halt_on_error=1"))
            print(f"Level {level} cross-thread handoff passed ({flags})")


def main():
    compiler = ROOT / "target/release/clust"
    fixtures = ROOT / "cli/tests/fixtures"
    check(compiler, 10, fixtures / "puro_collection.cl")
    check(compiler, 13, fixtures / "puro_persistent.cl")
    with tempfile.TemporaryDirectory() as work:
        for level in (11, 12, 13):
            for fixture in ("puro_general", "puro_collection", "puro_persistent"):
                src = Path(work) / "model.ll"
                exe = Path(work) / "model"
                ir = sp.check_output(
                    [compiler, "emit-llvm", fixtures / (fixture + ".cl"), "--release",
                     "--overflow-checks=on"],
                    env=dict(os.environ, CLUST_PURO_MODELS=str(level), CLUST_PURO="optimize"),
                    text=True)
                src.write_text(instrument(ir, "address"))
                sp.run(["clang", "-Wno-override-module", "-O1", "-fsanitize=address,undefined",
                        "-fno-sanitize-recover=all", src, "-o", exe], check=True)
                sp.run([exe], check=True, timeout=60)
                print(f"Level {level} {fixture} passed (address,undefined)")


if __name__ == "__main__":
    main()
