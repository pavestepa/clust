"""Cross-check pure native programs against both existing host interpreters."""
from pathlib import Path
import tempfile
import lab


def interpreters(root):
    # Compile a test-only oracle against the same source tree as R. No
    # interpreter or Rust executable is linked to a bootstrap generation.
    deps = []
    for name in ("frontend", "semantics", "core", "execution"):
        last = name == "execution"
        source = (lab.HERE / "oracle/execution.rs" if last else
                  lab.ROOT / "compiler" / name / "src/lib.rs")
        target = root / ("execution" if last else f"libclust_{name}.rlib")
        args = ["rustc", "--edition=2021", "-L", root, *deps]
        if not last:
            args += ["--crate-type=rlib", "--crate-name", "clust_" + name]
        result = lab.run([*args, source, "-o", target], cwd=root, timeout=600)
        assert not result.returncode, result.stderr[:1800]
        deps.extend(["--extern", f"clust_{name}={target}"])
    return target


def check(root, drivers):
    oracle = interpreters(root)
    cases = [
        ("fn main():i32 { return 42; }", 42),
        ("fn fib(n:i32):i32 { if n<2 {return n;} return fib(n-1)+fib(n-2); }"
         "fn main():i32 { return fib(10); }", 55),
        ("fn main():i32 {var s:i32=1; var i:i32=0; while i<10 {s+=i; i+=1;} return s;}", 46),
        ("fn plus(n:i32):i32 {return n+2;} fn main():i32 {"
         "let f:(i32)=>i32=plus;return f(17);}", 19),
        ("fn main():i32 {let t=(11,13,17); return t.1+t.2;}", 30),
    ]
    paths = []
    for i, (src, _) in enumerate(cases):
        path = root / f"case{i}.cl"
        path.write_text(src + "\n")
        paths.append(path)
    p = lab.run([oracle, *paths], cwd=root)
    assert p.returncode == 0 and not p.stderr, p.stderr[:1500]
    assert list(map(int, p.stdout.split())) == [n for _, n in cases for _ in range(2)]
    for driver in drivers:
        for path, (_, expected) in zip(paths, cases):
            for flag in ("on", "off"):
                out = lab.run([driver, "run", path, "--release", "--overflow-checks=" + flag], cwd=root)
                assert (out.returncode, out.stdout, out.stderr) == (expected, b"", b""), (path, out)
    return dict(binary=lab.sha(oracle), oracle=lab.sha(lab.HERE / "oracle/execution.rs"),
                modes=["on", "off"], cases=[dict(source=lab.sha(p), result=n)
                                            for p, (_, n) in zip(paths, cases)])


def compare(drivers):
    with tempfile.TemporaryDirectory(dir=lab.OUT) as folder:
        return check(Path(folder), drivers)
