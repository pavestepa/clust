//! A `var` parameter of a value type borrows the caller's place, so the
//! callee's writes update the caller in every reference interpreter.
use clust_core::{check::check, hir::Value, interpret, mir};
use clust_frontend::{parser::parse_application, source::SourceId};
use clust_semantics::OverflowChecks;

const SOURCE: &str = "
class C { pub v: i32; new(v: i32) { self.v = v; } }
fn swap(var a: i32, var b: i32) { let t = a; a = b; b = t; }
fn bump(var n: i32) { n += 1; }
fn set(var n: i32) { n = 9; }
fn main(): i32 {
    var x = 1;
    var y = 2;
    swap(x, y);
    var numbers = {1, 2};
    bump(numbers[1]);
    var c = C.new(5);
    bump(c.v);
    var z = 0;
    set(z);
    return x * 10000 + y * 1000 + numbers[1] * 100 + c.v * 10 + z;
}";

fn integer(value: Value) -> i128 {
    let Value::Integer(value) = value else {
        panic!("integer expected")
    };
    value.signed_value().unwrap()
}

fn program(text: &str) -> Result<clust_core::hir::Program, String> {
    let parsed = parse_application(SourceId(0), text);
    assert!(parsed.diagnostics.is_empty(), "{:?}", parsed.diagnostics);
    check(&parsed.module.unwrap()).map_err(|errors| format!("{errors:?}"))
}

#[test]
fn var_value_parameters_update_the_caller_in_both_interpreters() {
    let program = program(SOURCE).unwrap();
    let expected = 21_369;
    let hir = interpret::execute(
        &program,
        program.main.unwrap(),
        Vec::new(),
        OverflowChecks::Checked,
        100_000,
    )
    .unwrap();
    assert_eq!(integer(hir), expected);
    let lowered = mir::lower(&program);
    let mir = mir::interpret::execute(
        &lowered,
        lowered.main.unwrap(),
        Vec::new(),
        OverflowChecks::Checked,
        100_000,
    )
    .unwrap();
    assert_eq!(integer(mir), expected);
}

#[test]
fn var_value_parameters_require_a_mutable_argument_and_never_rebind() {
    for (text, code) in [
        (
            "fn bump(var n: i32) { n += 1; } fn main(): i32 { let x = 1; bump(x); return x; }",
            "E0317",
        ),
        (
            "class C { pub v: i32; new(v: i32) { self.v = v; } } fn replace(var c: C) { c = C.new(9); } fn main(): i32 { var c = C.new(1); replace(c); return c.v; }",
            "E0382",
        ),
    ] {
        let errors = program(text).unwrap_err();
        assert!(errors.contains(code), "{text}: {errors}");
    }
}

#[test]
fn var_value_parameters_update_the_caller_through_function_values() {
    let program = program(
        "fn bump(var n: i32): i32 { n += 1; return n; }
         fn apply(f: (var i32) => i32, var n: i32): i32 { return f(n); }
         fn main(): i32 { var x = 3; let r = apply(bump, x); return r * 10 + x; }",
    )
    .unwrap();
    let hir = interpret::execute(
        &program,
        program.main.unwrap(),
        Vec::new(),
        OverflowChecks::Checked,
        100_000,
    )
    .unwrap();
    assert_eq!(integer(hir), 44);
    let lowered = mir::lower(&program);
    let mir = mir::interpret::execute(
        &lowered,
        lowered.main.unwrap(),
        Vec::new(),
        OverflowChecks::Checked,
        100_000,
    )
    .unwrap();
    assert_eq!(integer(mir), 44);
}

#[test]
fn immutable_var_arguments_suggest_var_or_promotion() {
    let errors =
        program("fn bump(var n: i32) { n += 1; } fn main(): i32 { let x = 1; bump(x); return x; }")
            .unwrap_err();
    assert!(errors.contains("needs a mutable argument"), "{errors}");
    assert!(errors.contains("promote it with `var name;`"), "{errors}");
    let promoted = program(
        "fn bump(var n: i32) { n += 1; } fn main(): i32 { let x = 1; var x; bump(x); return x; }",
    )
    .unwrap();
    let value = interpret::execute(
        &promoted,
        promoted.main.unwrap(),
        Vec::new(),
        OverflowChecks::Checked,
        100_000,
    )
    .unwrap();
    assert_eq!(integer(value), 2);
}

#[test]
fn var_arguments_reject_temporaries() {
    for text in [
        "fn bump(var n: i32) { n += 1; } fn main(): i32 { bump(4); return 0; }",
        "fn compute(): i32 { return 4; } fn bump(var n: i32) { n += 1; } fn main(): i32 { bump(compute()); return 0; }",
        "class C { pub v: i32; new(v: i32) { self.v = v; } pub grow(var self) { self.v += 1; } } fn main(): i32 { C.new(1).grow(); return 0; }",
    ] {
        let errors = program(text).unwrap_err();
        assert!(errors.contains("E0317"), "{text}: {errors}");
        assert!(errors.contains("needs a mutable argument"), "{text}: {errors}");
        assert!(errors.contains("var t = ...; bump(t);"), "{text}: {errors}");
    }
}
