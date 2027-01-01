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
        use core.bytes.{push_text,match_text,append_range,append_zeros,copy_range};
        fn main(): i32 {
            var a: Array<u8> = [];
            var b: Array<u8> = [];
            assert(match_text(a, 0, ""));
            assert(!match_text(a, 1, ""));
            append_range(b, a, 0, 0);
            append_zeros(b, 0);
            copy_range(a, 0, b, 0, 0);
            push_text(a, "abcdefg");
            assert(a.capacity() == 8);
            append_range(b, a, 1, 5);
            assert(b.capacity() == 8);
            append_range(b, a, 0, 1);
            assert(match_text(b, 0, "bcdefa"));
            append_zeros(b, 2);
            assert(b.at(7) == 0);
            copy_range(b, 6, a, 4, 2);
            assert(match_text(b, 6, "ef"));
            assert(!match_text(b, 7, "ef"));
            b.reserve(64);
            push_text(b, "é");
            assert(match_text(b, 8, "é"));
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
    for call in ["copy_range(b, 1, a, 0, 1)", "append_range(b, a, 2, 0)"] {
        let project = Project::new(&format!(
            r#"
            use core.bytes.{{copy_range,append_range}};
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
        r#"pub extern "C" fn inspect(var data:Array<u8>):i32 {data.push(0);return 0;}"#,
        r#"pub extern "C" fn inspect(data:Array<u32>):i32 {return 0;}"#,
        r#"pub extern "C" fn inspect(data:Array<u8>):Array<u8> {return data;}"#,
        r#"extern "C" fn inspect():Array<u8>; fn main():i32 {return 0;}"#,
        r#"extern "C" fn inspect(data:Array<u8>, var dst:Array<u8>):i32;
            fn main():i32 { var a:Array<u8> = []; unsafe* {return inspect(a,a);} }"#,
    ] {
        fs::write(p.0.join("main.cl"), source).unwrap();
        assert!(!p.run(&["check", "main.cl"]).status.success(), "{source}");
    }
}

#[test]
fn projected_tuple_keeps_effects_and_faults_in_unused_fields() {
    for expr in ["trace(4)", "trace(4)/0"] {
        let project = Project::new(&format!(
            "fn trace(n:i32):i32 {{print(n);return n;}}
             fn last(p:(i32,i32,i32)):i32 {{return p.2;}}
             fn forward(p:(i32,i32,i32)):i32 {{return last(p);}}
             fn main():i32 {{let p=(trace(2),{expr},trace(7));return forward(p);}}"
        ));
        let ir = invoke(&project, "optimize", "emit-llvm");
        assert!(
            ir.status.success(),
            "{}",
            String::from_utf8_lossy(&ir.stderr)
        );
        assert!(!String::from_utf8_lossy(&ir.stdout).contains("{ i32, i32, i32 }"));
        let reference = invoke(&project, "off", "run");
        let planned = invoke(&project, "optimize", "run");
        assert_eq!(
            reference.status.code(),
            Some(if expr.contains('/') { 101 } else { 7 })
        );
        assert_eq!(planned.status, reference.status);
        assert_eq!(planned.stdout, reference.stdout);
        assert_eq!(planned.stderr, reference.stderr);
    }
}

#[test]
fn direct_async_leaves_share_one_slot_and_keep_fault_unwind() {
    for stop in ["false", "true"] {
        let project = Project::new(&format!(
            "class Guard {{new(){{}} drop(){{print(9);}}}}
            fn pause(n:i32):async i32 {{yield_now();return n+1;}}
            fn check(n:i32):async i32 {{sleep_millis(1);assert(!{stop});return n;}}
            fn main():async i32 {{let g=Guard.new();var n=0;while n<1000 {{n=pause(n);}}
                assert(n==1000);return check(7);}}"
        ));
        let ir = invoke(&project, "optimize", "emit-llvm");
        assert!(
            ir.status.success(),
            "{}",
            String::from_utf8_lossy(&ir.stderr)
        );
        let ir = String::from_utf8(ir.stdout).unwrap();
        assert_eq!(ir.matches("%child.slot =").count(), 1);
        assert!(!ir.contains("call ptr @calloc"));
        let reference = invoke(&project, "off", "run");
        let planned = invoke(&project, "optimize", "run");
        assert_eq!(
            reference.status.code(),
            Some(if stop == "true" { 101 } else { 7 }),
            "{}",
            String::from_utf8_lossy(&reference.stderr)
        );
        assert_eq!(planned.status, reference.status);
        assert_eq!(planned.stdout, b"9");
        assert_eq!(planned.stderr, reference.stderr);
    }
}

#[test]
fn spawn_and_recursive_activation_stay_heap_owned() {
    let project = Project::new(
        "fn leaf():async i32 {yield_now();return 3;}
        fn recurse(n:i32):async i32 {if n==0 {return leaf();}return recurse(n-1);}
        fn main():async i32 {let h=spawn(leaf());return recurse(3)+h.join();}",
    );
    let ir = invoke(&project, "optimize", "emit-llvm");
    assert!(
        ir.status.success(),
        "{}",
        String::from_utf8_lossy(&ir.stderr)
    );
    let ir = String::from_utf8(ir.stdout).unwrap();
    assert!(ir.contains("ret i32 8") && ir.contains("ret i32 4") && ir.contains("ret i32 3"));
    let run = invoke(&project, "optimize", "run");
    assert_eq!(
        run.status.code(),
        Some(6),
        "{}",
        String::from_utf8_lossy(&run.stderr)
    );
}

#[test]
fn cancellation_unwinds_a_parent_with_a_borrowed_child_slot() {
    let project = Project::new(
        "class Guard {new(){} drop(){print(9);}}
         fn timer():async i32 {sleep_millis(30000);return 1;}
         fn parent():async i32 {let guard=Guard.new();return timer();}
         fn main():async i32 {let task=spawn(parent());yield_now();task.cancel();print(3);return 7;}",
    );
    let ir = invoke(&project, "optimize", "emit-llvm");
    assert!(String::from_utf8_lossy(&ir.stdout).contains("ret i32 8"));
    for mode in ["off", "optimize"] {
        let run = invoke(&project, mode, "run");
        assert_eq!(
            run.status.code(),
            Some(7),
            "{}",
            String::from_utf8_lossy(&run.stderr)
        );
        assert_eq!(run.stdout, b"93");
    }
}

#[test]
fn http_byte_scan_preserves_suffix_and_absent_sentinel() {
    let project = Project::new(
        r#"use core.http.{find_byte};
        fn main(): i32 {
            var data: Array<u8> = [];
            assert(find_byte(data, 0, 0) == 0);
            data.push(255);
            data.push(0);
            data.push(255);
            assert(find_byte(data, 0, 255) == 0);
            assert(find_byte(data, 1, 255) == 2);
            assert(find_byte(data, 0, 0) == 1);
            assert(find_byte(data, 3, 255) == 3);
            assert(find_byte(data, 99, 255) == 3);
            assert(find_byte(data, 1, 13) == 3);
            return 0;
        }"#,
    );
    for mode in ["off", "optimize"] {
        let ir = invoke(&project, mode, "emit-llvm");
        assert!(
            ir.status.success(),
            "{}",
            String::from_utf8_lossy(&ir.stderr)
        );
        assert_eq!(
            String::from_utf8_lossy(&ir.stdout).contains("call ptr @memchr("),
            mode == "optimize"
        );
        let run = invoke(&project, mode, "run");
        assert!(
            run.status.success(),
            "{}",
            String::from_utf8_lossy(&run.stderr)
        );
    }
}

#[test]
fn readonly_export_borrows_c_storage_in_all_native_modes() {
    let p = Project::new(
        r#"extern "C" fn same(data: Array<u8>): i32;
        pub extern "C" fn inspect(seed:i32, a:Array<u8>, b:Array<u8>): i32 {
            if a.len()==0 {return seed;}
            unsafe* {assert(same(a)==1);}
            return seed + (a.at(a.len()-1) as i32) + (b.len() as i32);
        }"#,
    );
    fs::write(
        p.0.join("caller.c"),
        r#"
        #include <stdint.h>
        #include <stddef.h>
        extern int32_t inspect(int32_t,const uint8_t*,size_t,const uint8_t*,size_t);
        static const uint8_t bytes[] = {17,2,100};
        int32_t same(const uint8_t *p, size_t n) {return p == bytes && n == 3;}
        int main(void) {
            if (inspect(5, NULL, 0, NULL, 0) != 5) return 1;
            return inspect(7, bytes, 3, bytes+1, 2) != 109;
        }
    "#,
    )
    .unwrap();
    for mode in ["off", "analyze", "optimize"] {
        let ir = invoke(&p, mode, "emit-llvm");
        assert!(
            ir.status.success(),
            "{}",
            String::from_utf8_lossy(&ir.stderr)
        );
        fs::write(p.0.join("handler.ll"), ir.stdout).unwrap();
        let link = Command::new("clang")
            .current_dir(&p.0)
            .args([
                "-O3",
                "-Wno-override-module",
                "handler.ll",
                "caller.c",
                "-o",
                "caller",
            ])
            .output()
            .unwrap();
        assert!(
            link.status.success(),
            "{}",
            String::from_utf8_lossy(&link.stderr)
        );
        assert!(Command::new(p.0.join("caller")).status().unwrap().success());
    }
}
