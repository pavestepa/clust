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

/// Runs `main` in both reference interpreters and checks that they agree.
fn run_both(text: &str) -> i128 {
    let program = program(text).unwrap();
    let hir = interpret::execute(
        &program,
        program.main.unwrap(),
        Vec::new(),
        OverflowChecks::Checked,
        1_000_000,
    )
    .unwrap();
    let lowered = mir::lower(&program);
    let mir = mir::interpret::execute(
        &lowered,
        lowered.main.unwrap(),
        Vec::new(),
        OverflowChecks::Checked,
        1_000_000,
    )
    .unwrap();
    assert_eq!(integer(hir.clone()), integer(mir));
    integer(hir)
}

#[test]
fn named_local_copies_are_independent_and_class_aliases_rebind() {
    let value = run_both(
        "class C { pub v: i32; new(v: i32) { self.v = v; } }
         fn promoted(n: i32): i32 { var local = n; local += 1; return local; }
         fn shadowed(n: i32): i32 { var local = n; local *= 2; return local; }
         fn first(xs: {i32; 3}): i32 { var local = xs.copy(); local[0] += 5; return local[0]; }
         fn main(): i32 {
             let a = 4;
             let values = {1, 2, 3};
             var p = C.new(1); var q = C.new(2);
             var alias = p; alias.v += 10; alias = q; alias.v += 100;
             let calls = promoted(a) * 100000 + shadowed(a) * 10000 + first(values) * 1000;
             return calls + a * 100 + values[0] * 10 + p.v + q.v;
         }",
    );
    assert_eq!(value, 586_523);
}

#[test]
fn class_parameters_cannot_be_promoted() {
    let errors = program(
        "class C { pub v: i32; new(v: i32) { self.v = v; } } fn f(c: C): i32 { var c; c.v += 1; return c.v; } fn main(): i32 { let c = C.new(1); return f(c); }",
    )
    .unwrap_err();
    assert!(
        errors.contains("cannot promote a borrowed binding"),
        "{errors}"
    );
    assert!(errors.contains("`var c: T`"), "{errors}");
}

#[test]
fn large_read_only_values_are_callee_copies() {
    let value = run_both(
        "fn sum(xs: {i64; 8}): i64 { var t: i64 = 0; var i: usize = 0; while i < 8 { t += xs[i]; i += 1; } return t; }
         fn bumped(xs: {i64; 8}): i64 { var local = xs.copy(); local[0] += 100; return sum(local); }
         fn twice(f: ({i64; 8}) => i64, xs: {i64; 8}): i64 { return f(xs) * 2; }
         fn main(): i32 {
             var a: {i64; 8} = {1, 2, 3, 4, 5, 6, 7, 8};
             let total = sum(a) + bumped(a) * 100 + twice(sum, a) * 100000 + a[0];
             return total as i32;
         }",
    );
    assert_eq!(value, 7_213_637);
}

const FAULT: &str = "
class Guard { pub v: i32; new(v: i32) { self.v = v; } drop() { assert(self.v == 1); } }
fn set_then_fail(var n: i32) { n = 5; assert(n == 0); }
fn main(): i32 { var g = Guard.new(1); set_then_fail(g.v); return g.v; }";

#[test]
fn a_fault_in_the_callee_leaves_a_copied_in_value_unchanged() {
    // The guard's destructor runs while the fault propagates. It sees the value
    // from before the call, so the fault stays a single assertion failure.
    let program = program(FAULT).unwrap();
    let hir = interpret::execute(
        &program,
        program.main.unwrap(),
        Vec::new(),
        OverflowChecks::Checked,
        100_000,
    )
    .unwrap_err();
    let lowered = mir::lower(&program);
    let mir = mir::interpret::execute(
        &lowered,
        lowered.main.unwrap(),
        Vec::new(),
        OverflowChecks::Checked,
        100_000,
    )
    .unwrap_err();
    assert_eq!(hir.kind, interpret::TrapKind::Assertion, "{hir:?}");
    assert_eq!(mir.kind, interpret::TrapKind::Assertion, "{mir:?}");
}

#[test]
fn copy_out_transfers_an_owning_result_without_copying_it() {
    let source = "
        class Result { pub value: usize; new(value: usize) { self.value = value; } }
        fn step(var remaining: usize): Result {
            remaining -= 1;
            return Result.new(remaining);
        }
        fn main(): i32 {
            var remaining: usize = 2;
            let result = step(remaining);
            return (result.value + remaining) as i32;
        }";
    for prefix in ["", "[Copy] "] {
        let program = program(&format!("{prefix}{source}")).unwrap();
        let lowered = mir::lower(&program);
        let converted = mir::copy_in_out::apply(&lowered);
        mir::verify::verify(&converted).unwrap();
        let step = converted
            .functions
            .iter()
            .find(|f| f.name == "step")
            .unwrap();
        assert!(step.locals[step.parameters[0]].view.is_some());
        clust_core::llvm::emit(&lowered, OverflowChecks::Checked).unwrap();
        let value = mir::interpret::execute(
            &lowered,
            lowered.main.unwrap(),
            Vec::new(),
            OverflowChecks::Checked,
            100_000,
        )
        .unwrap();
        assert_eq!(integer(value), 2);
    }
}

#[test]
fn small_var_parameters_are_copied_in_and_out() {
    let program = program(SOURCE).unwrap();
    let lowered = mir::copy_in_out::apply(&mir::lower(&program));
    let swap = lowered.functions.iter().find(|f| f.name == "swap").unwrap();
    assert!(swap
        .parameters
        .iter()
        .all(|p| swap.locals[*p].view.is_none()));
    let effects = mir::suspension::infer(&lowered);
    let movable = mir::suspension::movable_tasks(&lowered, &effects);
    let id = lowered
        .functions
        .iter()
        .position(|f| f.name == "bump")
        .unwrap();
    assert!(movable[id]);
}

const DISJOINT: &str = "
class Account { pub balance: i64; new(b: i64) { self.balance = b; } }
fn mix(var a: {i64; 4}, var b: {i64; 4}) { a[0] += b[0]; b[1] += 1; }
fn add(var a: {i64; 4}, b: {i64; 4}) { a[2] += b[2]; }
fn shift(var a: Account, var b: Account) { a.balance -= 1; b.balance += 1; }
fn pick(n: usize): usize { return n; }
fn main(): i32 {
    var v: {{i64; 4}; 3} = {{1, 2, 3, 4}, {5, 6, 7, 8}, {9, 10, 11, 12}};
    var xs = {Account.new(10), Account.new(20)};
    let i = pick(0);
    let j = pick(J);
    mix(v[i], v[j]);
    add(v[j], v[i]);
    mix(v[i], v[i + 1]);
    shift(xs[i], xs[j]);
    return (v[0][0] * 1000 + v[1][1] * 100 + v[1][2] * 10 + xs[0].balance) as i32;
}";

#[test]
fn distinct_array_elements_can_be_passed_to_one_call() {
    // `v[0][0]` = 1 + 5 + 5, `v[1][1]` = 6 + 1 + 1, `v[1][2]` = 7 + 3,
    // `xs[0].balance` = 9.
    let value = run_both(&DISJOINT.replace("J", "1"));
    assert_eq!(value, 11 * 1000 + 8 * 100 + 10 * 10 + 9);
}

#[test]
fn equal_indices_trap_in_both_interpreters() {
    let program = program(&DISJOINT.replace("J", "0")).unwrap();
    let hir = interpret::execute(
        &program,
        program.main.unwrap(),
        Vec::new(),
        OverflowChecks::Checked,
        1_000_000,
    )
    .unwrap_err();
    let lowered = mir::lower(&program);
    let mir = mir::interpret::execute(
        &lowered,
        lowered.main.unwrap(),
        Vec::new(),
        OverflowChecks::Checked,
        1_000_000,
    )
    .unwrap_err();
    assert_eq!(hir.kind, interpret::TrapKind::Assertion);
    assert_eq!(mir.kind, interpret::TrapKind::Assertion);
}

#[test]
fn statically_equal_elements_are_still_rejected() {
    for call in [
        "mix(v[0], v[0]);",
        "mix(v[i], v[i]);",
        "mix(v[i], v[1]); mix(v[1], v[1]);",
    ] {
        let source = format!(
            "fn mix(var a: {{i64; 4}}, var b: {{i64; 4}}) {{ a[0] += b[0]; }}
             fn main(): i32 {{ var v: {{{{i64; 4}}; 2}} = {{{{1, 2, 3, 4}}, {{5, 6, 7, 8}}}}; let i: usize = 0; {call} return v[0][0] as i32; }}"
        );
        let errors = program(&source).unwrap_err();
        assert!(errors.contains("E0381"), "{call}: {errors}");
    }
}
