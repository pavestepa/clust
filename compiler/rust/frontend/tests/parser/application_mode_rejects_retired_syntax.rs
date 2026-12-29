use super::*;
use clust_frontend::parser::{parse_application, DEPRECATED_SYNTAX};

fn application_failure(text: &str) -> (String, String) {
    let parsed = parse_application(SourceId(0), text);
    assert!(parsed.module.is_none(), "application mode accepted {text}");
    let diagnostic = &parsed.diagnostics[0];
    (diagnostic.code.into(), diagnostic.message.clone())
}

#[test]
fn application_mode_rejects_retired_syntax() {
    for (text, message) in [
        ("fn f() -> i32 { return 1; }", "use `: T` for result types"),
        (
            "class C { new() {} pub value(self) -> i32 { return 1; } }",
            "use `: T` for result types",
        ),
        (
            "interface Read { call(self) -> i32; }",
            "use `: T` for result types",
        ),
        (
            "fn f(): i32 { let g = fn(): i32 { return 1; }; return g(); }",
            "use `(x: T) => R { ... }`",
        ),
        (
            "fn f(): i32 { let g = fn() -> i32 { return 1; }; return g(); }",
            "use `(x: T) => R { ... }`",
        ),
        (
            "use core.weak.{Weak};\nfn f(): i32 { return 0; }",
            "use the `weak T` type qualifier",
        ),
        ("use core.weak.Weak;", "use the `weak T` type qualifier"),
        (
            "use core.{vec.Vec, weak.*};",
            "use the `weak T` type qualifier",
        ),
        (
            "fn f(): i32 { let x = 1; let ref y = x; return y; }",
            "`ref` and `*` are not part of Clust",
        ),
        (
            "fn f(): i32 { var x = 1; let ref var y = x; return y; }",
            "`ref` and `*` are not part of Clust",
        ),
        (
            "fn f(): i32 { let p = (1, 2); let (ref a, b) = p; return a + b; }",
            "`ref` and `*` are not part of Clust",
        ),
        (
            "fn f(c: C): i32 { return match c { C.Item { ref value } => 1, C.Empty => 0 }; }",
            "`ref` and `*` are not part of Clust",
        ),
        (
            "fn f(): i32 { var x = 1; *x = 2; return x; }",
            "`ref` and `*` are not part of Clust",
        ),
        (
            "fn f(x: i32): i32 { return *x + 1; }",
            "`ref` and `*` are not part of Clust",
        ),
    ] {
        let (code, diagnostic) = application_failure(text);
        assert_eq!(code, DEPRECATED_SYNTAX, "{text}: {diagnostic}");
        assert!(diagnostic.contains(message), "{text}: {diagnostic}");
    }
}

#[test]
fn application_mode_accepts_current_syntax() {
    for text in [
        "fn f(): i32 { return 1; }",
        "class C { new() {} pub value(self): i32 { return 1; } }",
        "fn f(): i32 { let g = (x: i32) => i32 { return x; }; return g(1); }",
        "fn f(): i32 { var n = 0; let g = var () => i32 { n += 1; return n; }; return g(); }",
        "class Item { new() {} }\nfn f(item: Item): weak Item { return item; }",
        "use core.vec.{Vec};\nuse core.time.{sleep, yield_now};",
        "fn f(a: i32, b: i32): i32 { return a * b; }",
        "fn f(): i32 { var numbers = {1, 2}; numbers[0] += numbers[1]; return numbers[0]; }",
    ] {
        let parsed = parse_application(SourceId(0), text);
        assert!(
            parsed.diagnostics.is_empty(),
            "{text}: {:#?}",
            parsed.diagnostics
        );
    }
}

#[test]
fn lenient_mode_still_accepts_retired_syntax() {
    module("fn f() -> i32 { return 1; }");
    module("class C { new() {} pub value(self) -> i32 { return 1; } }");
    module("fn f(): i32 { let g = fn() -> i32 { return 1; }; return g(); }");
    module("use core.weak.{Weak};");
    module("fn f(): i32 { var x = 1; let ref var y = x; *y = 2; return x; }");
    module("fn f(c: C): i32 { return match c { C.Item { ref value } => 1, C.Empty => 0 }; }");
}

#[test]
fn system_subset_diagnostics_point_to_the_native_compiler() {
    for source in [
        "unsafe fn read() {}",
        "fn read(p: *i32) {}",
        r#"fn apply(cb: extern "C" (i32) => i32) {}"#,
        "fn main() { let x = 1; unsafe* { let p = &x; } }",
        "#[repr(C)] struct Record { pub value: i32 }",
    ] {
        let (_, message) = application_failure(source);
        assert!(
            message.contains("native Clust compiler"),
            "{source}: {message}"
        );
    }
}
