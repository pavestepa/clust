use super::*;

fn invoke(project: &Project, mode: &str, action: &str) -> Output {
    Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_PURO", mode)
        .env("CLUST_RUSTC", "/missing")
        .env("CLUST_CARGO", "/missing")
        .args([action, "main.cl", "--release"])
        .output()
        .unwrap()
}

#[test]
fn byte_plans_preserve_growth_empty_ranges_and_utf8() {
    let project = Project::new(
        r#"
        use core.bytes.{pushText,matchText,appendRange,appendZeros,copyRange};
        fn main(): i32 {
            var a: Array<u8> = [];
            var b: Array<u8> = [];
            assert(matchText(a, 0, ""));
            assert(!matchText(a, 1, ""));
            appendRange(b, a, 0, 0);
            appendZeros(b, 0);
            copyRange(a, 0, b, 0, 0);
            pushText(a, "abcdefg");
            assert(a.capacity() == 8);
            appendRange(b, a, 1, 5);
            assert(b.capacity() == 8);
            appendRange(b, a, 0, 1);
            assert(matchText(b, 0, "bcdefa"));
            appendZeros(b, 2);
            assert(b.at(7) == 0);
            copyRange(b, 6, a, 4, 2);
            assert(matchText(b, 6, "ef"));
            assert(!matchText(b, 7, "ef"));
            b.reserve(64);
            pushText(b, "é");
            assert(matchText(b, 8, "é"));
            assert(b.len() == 10);
            return 0;
        }"#,
    );
    let ir = invoke(&project, "optimize", "emit-llvm");
    assert!(
        ir.status.success(),
        "{}",
        String::from_utf8_lossy(&ir.stderr)
    );
    let ir = String::from_utf8(ir.stdout).unwrap();
    for op in ["@llvm.memmove", "@llvm.memset", "@memcmp", "bytes.slow"] {
        assert!(ir.contains(op), "missing {op}");
    }
    for mode in ["off", "optimize"] {
        let run = invoke(&project, mode, "run");
        assert!(
            run.status.success(),
            "{mode}: {}",
            String::from_utf8_lossy(&run.stderr)
        );
    }
}

#[test]
fn invalid_byte_ranges_keep_the_original_fault() {
    for call in ["copyRange(b, 1, a, 0, 1)", "appendRange(b, a, 2, 0)"] {
        let project = Project::new(&format!(
            r#"
            use core.bytes.{{copyRange,appendRange}};
            fn main(): i32 {{
                var a: Array<u8> = [];
                var b: Array<u8> = [];
                a.push(3);
                b.reserve(64);
                {call};
                return 0;
            }}"#
        ));
        let baseline = invoke(&project, "off", "run");
        let planned = invoke(&project, "optimize", "run");
        assert_eq!(baseline.status.code(), Some(101), "{:?}", baseline.stderr);
        assert_eq!(planned.status, baseline.status);
        assert_eq!(planned.stderr, baseline.stderr);
    }
}

#[test]
fn buffer_imports_require_scoped_byte_loans() {
    let p = Project::new(
        r#"extern "C" fn inspect(data:Array<u8>, var dst:Array<u8>):i32;
        fn main():i32 {
            var a:Array<u8> = [];
            var b:Array<u8> = [];
            unsafe* {return inspect(a,b);}
        }"#,
    );
    let ir = invoke(&p, "off", "emit-llvm");
    assert!(
        ir.status.success(),
        "{}",
        String::from_utf8_lossy(&ir.stderr)
    );
    assert!(String::from_utf8_lossy(&ir.stdout).contains("@inspect(ptr, i64, ptr, i64)"));
    assert!(!p.run(&["emit-rust", "main.cl"]).status.success());
    for source in [
        r#"extern "C" fn inspect(data:Array<u8>):i32;
            fn main():i32 { var a:Array<u8> = []; return inspect(a); }"#,
        r#"extern "C" fn inspect(data:Array<u32>):i32; fn main():i32 {return 0;}"#,
        r#"pub extern "C" fn inspect(data:Array<u8>):i32 {return 0;}"#,
        r#"extern "C" fn inspect():Array<u8>; fn main():i32 {return 0;}"#,
        r#"extern "C" fn inspect(data:Array<u8>, var dst:Array<u8>):i32;
            fn main():i32 { var a:Array<u8> = []; unsafe* {return inspect(a,a);} }"#,
    ] {
        fs::write(p.0.join("main.cl"), source).unwrap();
        assert!(!p.run(&["check", "main.cl"]).status.success(), "{source}");
    }
}
