"""Run file-mode baseline builds against independent expected results and R."""
from pathlib import Path
import subprocess
import tempfile

import lab
import c6_compare
import ownership


def observed(result):
    return result.returncode, result.stdout, result.stderr


def exercise(driver, directory, mode="off"):
    assert driver.resolve() not in (lab.HOST.resolve(), lab.BIN.resolve())
    root = Path(directory)
    source = root / "example.cl"
    product = root / "output with spaces"
    checks = []
    executions = {}

    def record(name, result, kind):
        # Normalize the path only in the receipt, after comparing raw bytes.
        status, stdout, stderr = result
        executions[name] = dict(source=lab.sha(source), kind=kind, status=status,
                                stdout=stdout.decode(),
                                stderr=stderr.replace(str(root).encode(), b"$TMP").decode())

    def compare_ir(overflow, expected=0):
        flags = ["--release", overflow]
        control = lab.run([lab.HOST, "emit-llvm", source, *flags], mode=mode)
        actual = lab.run([driver, "emit-llvm", source, *flags], mode=mode)
        assert control.returncode == expected, (source.read_text(), control.stderr[:512])
        assert observed(actual) == observed(control), (source.read_text(), actual.stderr[:512],
                                                       control.stderr[:512])
        assert bool(actual.stdout) == (expected == 0)
        return observed(control)

    def build(*flags, success=True, output=product):
        args = ["build", source, "--release", *flags, "-o", output]
        control = lab.run([lab.HOST, *args], mode=mode)
        assert (control.returncode == 0) == success, (args, observed(control))
        expected = observed(control)
        run = observed(lab.run([product])) if success and output == product else None
        reference_object = lab.sha(output) if success and "--emit=object" in flags else None
        if success:
            output.unlink()
        actual = lab.run([driver, *args], mode=mode)
        assert observed(actual) == expected, (args, expected, observed(actual))
        if reference_object is not None:
            assert lab.sha(output) == reference_object
        if run is not None:
            current = observed(lab.run([product]))
            assert current == run, (source.read_text(), current, run)
        return run

    def execute(name, body, status, stdout=b"", panic=False, checked=True):
        source.write_text(body)
        flag = "--overflow-checks=" + ("on" if checked else "off")
        compare_ir(flag)
        run = build(flag)
        assert run[:2] == (status, stdout), (name, run)
        assert b"Clust panic" in run[2] if panic else not run[2], run
        record(name, run, "checked" if checked else "wrapping")
        checks.append(name)

    execute("return", "fn main(): i32 { return 42; }", 42)
    execute("bytes", r'fn main() { println("a\x00b"); }', 0, b"a\x00b\n")
    overflow = "fn inc(n: i32): i32 { return n+1; }\nfn main(): i32 { return inc(2147483647); }"
    execute("checked", overflow, 101, panic=True)
    execute("wrapping", overflow, 0, checked=False)
    execute("bounds", "fn read(i: usize): i32 { let a = [1,2]; return a[i]; }\n"
            "fn main(): i32 { return read(2); }", 101, panic=True)
    execute("replacement", """
class Item {
    n: i32
    new(value: i32) { self.n = value; }
    drop() { println(self.n); }
}
fn main(): i32 {
    var a = Item.new(1);
    let b = Item.new(2);
    a = Item.new(3);
    return 7;
}
""", 7, b"1\n3\n2\n")
    execute("unwind", source.read_text().replace("return 7;", "assert(false); return 7;"),
            101, b"1\n3\n2\n", panic=True)
    execute("suspend", """fn child(n: i32): async i32 { yield_now(); return n+2; }
fn main(): async i32 { return child(40); }
""", 42)
    execute("copy-in-out", "fn bump(var n: i32) { n += 2; }\n"
            "fn main(): i32 { var n = 40; bump(n); return n; }", 42)
    for name, body, status, stdout in ownership.cases():
        execute("owning-return-" + name, body, status, stdout, panic=status == 101)
    execute("disjoint", """fn add(var x: i32, var y: i32) { x += 2; y += 1; }
fn run(i: usize, j: usize): i32 {
    var a = [1, 2];
    add(a[i], a[j]);
    return a[0]+a[1];
}
fn main(): i32 { return run(0,1); }
""", 6)
    execute("alias-panic", source.read_text().replace("run(0,1)", "run(1,1)"), 101, panic=True)

    execute("owned-string", """use core.string.String;
fn main(): i32 {
    var a = String.new("xy");
    let b = String.new("7");
    a.append("1234");
    a.append_string(b);
    a.push('!');
    assert(a.at(0) == 120);
    assert(a.byte_at(6) == 55);
    assert(a.len() == 8);
    assert(a.char_count() == 8);
    a.clear();
    assert(a.is_empty());
    assert(a.equals(String.new("")));
    return 42;
}
""", 42)
    execute("string-bounds", """use core.string.String;
fn main(): i32 { var a = String.new(""); a.append("x"); return a.at(1) as i32; }
""", 101, panic=True)
    execute("indirect", """fn delayed(n:i32): async i32 {yield_now();return n+1;}
fn fast(n:i32): i32 {return n+2;}
fn main(): async i32 {
    var f: var (i32) => async i32 = delayed;
    let first = f(2);
    f = fast;
    return first+f(2);
}
""", 7)
    execute("indirect-argument", """fn delayed(n:i32): async i32 {yield_now();return n+1;}
fn apply(f:(i32)=>async i32,n:i32):async i32 {return f(n);}
fn main():async i32 {return apply(delayed,6);}
""", 7)
    execute("cancel", """fn job(x:i32):async i32 {yield_now();return x;}
fn main():async i32 {let a=spawn(job(1));let b=spawn(job(2));a.cancel();return b.join();}
""", 2)
    execute("shared", """fn job(s:shared i32):async i32 {s.edit(n=>{n+=1;});return s.read(n=>n);}
fn main():async i32 {let s=shared 0;let a=spawn(job(s));return a.join();}
""", 1)
    execute("constructor-unwind", """class Leaf {
    n:i32;
    new(n:i32){self.n=n;}
    drop(){println(self.n);}
}
class Pair {
    one:Leaf;
    two:Leaf;
    new(){self.one=Leaf.new(1);assert(false);self.two=Leaf.new(2);}
    drop(){println(9);}
}
fn main(){let a=Pair.new();}
""", 101, b"1\n", panic=True)
    resource = "class R {pub id:i32; new(n:i32){self.id=n;} drop(){print(self.id);} }\n"
    execute("array-replace", resource + """
fn replace(i:usize):i32 {
    var t = {R.new(1),R.new(2)};
    t[i]=R.new(3);
    t[i]=R.new(5);
    return t[i].id;
}
fn main():i32{return replace(1);}
""", 5, b"2315")
    execute("array-replace-unwind", resource.replace("print(self.id);", "print(self.id);assert(self.id!=4);") +
            "fn replace(i:usize):i32{var t={R.new(1),R.new(4)};t[i]=R.new(3);return 0;}"
            "fn main():i32{return replace(1);}", 101, b"431", panic=True)
    execute("array-move", resource +
            "fn take(i:usize):R{let t={R.new(1),R.new(2),R.new(3)};return t[i];}"
            "fn main():i32{let r=take(1);print(0);return r.id;}", 2, b"1302")
    execute("array-move-bounds", source.read_text().replace("take(1)", "take(3)"),
            101, b"123", panic=True)
    execute("array-static", resource +
            "fn main():i32{var t={R.new(1),R.new(2)};t[0]=R.new(3);print(0);return t[0].id;}",
            3, b"1032")
    execute("tuple-replace", resource +
            "fn main():i32{var t=(R.new(1),R.new(2));t.0=R.new(3);print(0);return t.0.id;}",
            3, b"1032")

    def example(name):
        return (lab.REFERENCE / "examples" / name / "main.cl").read_text()

    for name, status, stdout in [
        ("clust_weak", 7, b"9\n7\n"), ("clust_weak_backedge", 7, b"1\n2\n"),
        ("clust_continuations_resources", 0, b"40\n1\n1\n"), ("owned_buffer", 7, b""),
        ("clust_vec", 9, b""), ("clust_iteration", 16, b"8\n9\n"),
        ("clust_animals", 5, b"20\n10\n30\n10\n"), ("ffi", 7, b""),
        ("clust_string", 0, "Hello, 🌍\n".encode()),
    ]:
        execute(name, example(name), status, stdout)
    execute("async-partial", example("owned_buffer").replace("main(): i32 {",
            "main(): async i32 {yield_now();"), 7)

    # The Rust build command can fall back to Rust source. Native refusals
    # are compared at emit-llvm and must leave the Clust output untouched.
    for name, body in [
        ("mixed-export", 'pub extern "C" fn add(x:i32):i32{return x;} fn main(){}'),
        ("async-effect", "fn slow():async i32{yield_now();return 5;}"
                         "fn main():i32{let f:()=>i32=slow;return f();}"),
        ("invalid-entry", "fn main(): bool { return true; }"),
        ("wide-output", "fn main(){let wide:u128=123;println(wide);}"),
        ("weak-identity", example("clust_weak_identity")),
    ]:
        source.write_text(body)
        refusal = compare_ir("--overflow-checks=on", expected=1)
        previous = lab.sha(product)
        for option in ([], ["--emit=object"], ["--emit=staticlib"]):
            result = lab.run([driver, "build", source, "--release", *option, "-o", product],
                             mode=mode)
            assert observed(result) == refusal, (name, observed(result), refusal)
            assert lab.sha(product) == previous
        record(name, refusal, "refusal")
        checks.append(name)

    source.write_text('pub extern "C" fn add(x: i32, y: i32): i32 { return x+y; }')
    compare_ir("--overflow-checks=on")
    client = root / "client.c"
    client.write_text("extern int add(int, int);\nint main(void) { return add(15,27); }\n")
    for kind, suffix in (("object", ".o"), ("staticlib", ".a")):
        library = root / ("libexample" + suffix)
        build("--emit=" + kind, output=library)
        linked = lab.run(["clang", client, library, "-o", product])
        assert linked.returncode == 0, observed(linked)
        result = observed(lab.run([product]))
        assert result == (42, b"", b"")
        record(kind, result, "C client")
        checks.append(kind)
    before = lab.sha(product)
    build(success=False)
    assert lab.sha(product) == before
    checks.append("missing-main")
    before = lab.sha(source)
    build("--emit=object", success=False, output=source)
    assert lab.sha(source) == before
    checks.append("protect-source")
    alias = root / "alias.cl"
    alias.symlink_to(source)
    build("--emit=object", success=False, output=alias)
    assert alias.is_symlink() and lab.sha(source) == before
    checks.append("protect-symlink")

    for variable, kind in [("CLUST_CLANG", "object"), ("CLUST_AR", "staticlib")]:
        env = lab.env(mode)
        env[variable] = str(root / "absent tool")
        args = ["build", source, "--release", "--emit=" + kind, "-o", product]
        previous = lab.sha(product)
        runs = [subprocess.run([compiler, *args], cwd=lab.REFERENCE,
                               env=env, capture_output=True, timeout=120)
                for compiler in (lab.HOST, driver)]
        assert runs[0].returncode == 1 and observed(runs[0]) == observed(runs[1]), (
            variable, [observed(run) for run in runs])
        assert lab.sha(product) == previous
        checks.append("missing-" + variable.lower())
    assert not list(root.glob(".clust-*"))
    return dict(binary=lab.sha(driver), total=len(checks), passed=checks, observations=executions)


def test_driver(driver, mode="off"):
    with tempfile.TemporaryDirectory(dir=lab.OUT) as directory:
        return exercise(driver, directory, mode)


if __name__ == "__main__":
    binaries = c6_compare.build_drivers(reuse=True)
    records = {}
    for mode, binary in binaries.items():
        records[mode] = test_driver(binary)
        print(mode, records[mode]["total"], "checks passed", flush=True)
    assert records["off"]["passed"] == records["optimize"]["passed"]
    assert records["off"]["observations"] == records["optimize"]["observations"]
    assert all(row["total"] == 50 and len(row["observations"]) == 45
               for row in records.values())
    lab.save_json(c6_compare.DEST / "native.json",
                  dict(host=lab.sha(lab.HOST), runtime=lab.sha(lab.RUNTIME),
                       target="off", modes=records))
