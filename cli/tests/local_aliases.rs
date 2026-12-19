//! The native driver and the Rust frontend must agree, independently of PURO.
use std::{fs, process::Command};

fn verify(source: &str, expected: Result<(i32, &str), &str>) {
    let path = std::env::temp_dir().join(format!(
        "clust-alias-{}-{:?}.cl",
        std::process::id(),
        std::thread::current().id()
    ));
    fs::write(&path, source).unwrap();
    for rust in [false, true] {
        for coli in [false, true] {
            for op in ["check", "emit-llvm", "run"] {
                if op == "run" && expected.is_err() {
                    continue;
                }
                let mut cmd = Command::new(env!("CARGO_BIN_EXE_clust"));
                cmd.env_remove("CLUST_PURO")
                    .arg(op)
                    .arg(&path)
                    .arg("--release");
                if rust {
                    cmd.arg("--by-rust-compile");
                }
                if coli {
                    cmd.arg("--coli-only");
                }
                let out = cmd.output().unwrap();
                let error = String::from_utf8_lossy(&out.stderr);
                match expected {
                    Err(code) => {
                        assert!(
                            !out.status.success() && error.contains(code),
                            "{cmd:?} {error}"
                        );
                    }
                    Ok((exit, trace)) if op == "run" => {
                        assert_eq!(out.status.code(), Some(exit), "{cmd:?} {error}");
                        assert_eq!(out.stdout, trace.as_bytes(), "{cmd:?}");
                    }
                    Ok(_) => assert!(out.status.success(), "{cmd:?} {error}"),
                }
            }
        }
    }
    fs::remove_file(path).unwrap();
}

const PROGRAM: &str = r#"
class Counter {
    pub value: i32
    new(v: i32) { self.value = v; }
    pub fn inc(var self) { self.value += 1; }
    drop() { println(self.value); }
}
fn relay(c: Counter): Counter { return c; }
fn forward(c: Counter): Counter { return relay(c); }
fn twice(var c: Counter) { c.value = c.value + c.value; }
fn read_write(a: Counter, var b: Counter) { b.value = a.value; }
fn write_read(var a: Counter, b: Counter) { a.value = b.value; }
fn write_both(var a: Counter, var b: Counter) { a.inc(); b.inc(); }
fn main(): i32 {
    var c = Counter.new(4);
    let watch = forward(c);
    // BODY
    return watch.value;
}
"#;

#[test]
fn forwarding_preserves_identity_and_independent_clone() {
    let source = include_str!("../../examples/classes/main.cl")
        .replace("return moved.read()", "foo(counter); return moved.read()")
        + "\nfn foo(var c: Counter) { c.value = c.value + c.value; }\n";
    verify(&source, Ok((22, "")));
    verify(
        &PROGRAM.replace(
            "// BODY",
            "let was = watch.value; twice(c); assert(was == 4);",
        ),
        Ok((8, "8\n")),
    );
    verify(
        &PROGRAM.replace("// BODY", "twice(c); assert(watch.value == 9);"),
        Ok((101, "8\n")),
    );
}

#[test]
fn alternating_writes_and_rebinding_keep_one_drop_per_owner() {
    let code = PROGRAM.replace(
        "// BODY",
        r#"
        var a = c;
        var i = 0;
        while i < 4 {
            if i % 2 == 0 { c.inc(); } else { a.inc(); }
            i += 1;
        }
        assert(watch.value == 8);
        var b = Counter.new(20);
        a = b;
        a.inc();
        c.inc();
        if b.value == 21 { return watch.value; }
        assert(false);
    "#,
    );
    verify(&code, Ok((9, "21\n9\n")));
}

#[test]
fn simultaneous_access_invalidation_and_readonly_promotion_stay_illegal() {
    for stmt in [
        "write_read(c, watch);",
        "read_write(watch, c);",
        "var a = c; write_both(a, c);",
        "twice(c); c = Counter.new(5);",
    ] {
        verify(&PROGRAM.replace("// BODY", stmt), Err("E0381"));
    }
    verify(&PROGRAM.replace("// BODY", "watch.inc();"), Err("E0317"));
    verify(
        &PROGRAM.replace("// BODY", "var watch; watch.inc();"),
        Err("E0317"),
    );
    let ambiguous = PROGRAM
        .replace(
            "let watch = forward(c);",
            "var b = Counter.new(5); let watch = pick(c, b, c.value == 4);",
        )
        .replace("// BODY", "twice(c);")
        + "\nfn pick(a: Counter, b: Counter, flag: bool): Counter { if flag { return b; } return a; }";
    verify(&ambiguous, Err("E0381"));
}
