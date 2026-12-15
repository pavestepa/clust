//! Destructor traces must agree between the LLVM backend, run with no Rust
//! toolchain available, the reference evaluator and the Rust fallback.
use super::*;

const RESOURCE: &str =
    "class R { pub id: i32; new(id: i32) { self.id = id; } drop() { print(self.id); } }\n";
const FAILING: &str = "class R { pub id: i32; new(id: i32) { self.id = id; } drop() { print(self.id); assert(self.id != 4); } }\n";

enum Outcome {
    Exit(i32),
    Panic,
    Bounds,
    Abort,
}

fn traces_agree(source: &str, trace: &str, outcome: Outcome) {
    let project = Project::new(source);
    let llvm = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_RUSTC", project.0.join("missing-rustc"))
        .env("CLUST_CARGO", project.0.join("missing-cargo"))
        .args(["run", "main.cl"])
        .output()
        .unwrap();
    let stderr = String::from_utf8_lossy(&llvm.stderr);
    assert_eq!(String::from_utf8_lossy(&llvm.stdout), trace, "{stderr}");
    check(&llvm.status, &outcome, &stderr);

    let eval = project.run(&["eval", "main.cl"]);
    let printed = String::from_utf8_lossy(&eval.stdout);
    let failure = String::from_utf8_lossy(&eval.stderr);
    assert!(printed.starts_with(trace), "{printed} {failure}");
    match outcome {
        Outcome::Exit(code) => assert!(
            printed.contains(&format!("raw: {code} ")),
            "{printed} {failure}"
        ),
        Outcome::Bounds => assert!(failure.contains("Bounds"), "{failure}"),
        Outcome::Panic => assert!(failure.contains("Assertion"), "{failure}"),
        Outcome::Abort => assert!(failure.contains("DoublePanic"), "{failure}"),
    }

    let source = project.run(&["emit-rust", "main.cl"]);
    assert!(source.status.success());
    fs::write(project.0.join("fallback.rs"), &source.stdout).unwrap();
    let rustc = std::env::var("RUSTC").unwrap_or_else(|_| "rustc".into());
    let compiled = Command::new(rustc)
        .current_dir(&project.0)
        .args(["--edition", "2021", "-O", "fallback.rs", "-o", "fallback"])
        .output()
        .unwrap();
    assert!(
        compiled.status.success(),
        "{}",
        String::from_utf8_lossy(&compiled.stderr)
    );
    let fallback = Command::new(project.0.join("fallback")).output().unwrap();
    // An abort loses the fallback's buffered output; only its status counts.
    if !matches!(outcome, Outcome::Abort) {
        assert_eq!(String::from_utf8_lossy(&fallback.stdout), trace);
    }
    check(&fallback.status, &outcome, "");
}

fn check(status: &std::process::ExitStatus, outcome: &Outcome, stderr: &str) {
    match outcome {
        Outcome::Exit(code) => assert_eq!(status.code(), Some(*code), "{stderr}"),
        Outcome::Panic | Outcome::Bounds => assert_eq!(status.code(), Some(101), "{stderr}"),
        Outcome::Abort => {
            use std::os::unix::process::ExitStatusExt;
            assert!(
                status.signal() == Some(6) || status.code() == Some(134),
                "{status:?} {stderr}"
            );
        }
    }
}

#[test]
fn nested_fields_arrays_and_variants_drop_in_order() {
    traces_agree(
        &format!(
            "{RESOURCE}class Pair {{ pub a: R; pub b: R; new(a: i32, b: i32) {{ self.a = R.new(a); self.b = R.new(b); }} drop() {{ print(9); }} }}
enum E {{ A(R, i32), B, C(R) }}
fn pick(n: i32): E {{ if n == 0 {{ return E.A(R.new(10), 1); }} if n == 1 {{ return E.B; }} return E.C(R.new(11)); }}
fn main(): i32 {{
    let p = Pair.new(1, 2);
    let xs = {{{{R.new(5), R.new(6)}}, {{R.new(7), R.new(8)}}}};
    let e0 = pick(0);
    let e1 = pick(1);
    let e2 = pick(2);
    return p.a.id + xs[1][0].id;
}}"
        ),
        "11105678912",
        Outcome::Exit(8),
    );
}

#[test]
fn early_return_drops_only_live_locals() {
    traces_agree(
        &format!(
            "{RESOURCE}fn pick(n: i32): i32 {{
    let a = {{R.new(1), R.new(2)}};
    if n > 0 {{ let b = R.new(3); return n; }}
    let c = R.new(4);
    return 0;
}}
fn main(): i32 {{ let x = pick(1); print(0); let y = pick(0); return x + y; }}"
        ),
        "3120412",
        Outcome::Exit(1),
    );
}

#[test]
fn moved_parts_are_not_dropped_again() {
    traces_agree(
        &format!(
            "{RESOURCE}enum E {{ A(R, R), B(R) }}
fn make(n: i32): E {{ if n == 0 {{ return E.A(R.new(1), R.new(2)); }} return E.B(R.new(3)); }}
fn main(): i32 {{
    let e = make(0);
    let x = match e {{ E.A(a, _) => a.id, E.B(c) => c.id }};
    print(0);
    let t = {{R.new(4), R.new(5)}};
    let first = t[0];
    print(0);
    return x * 10 + first.id;
}}"
        ),
        "120045",
        Outcome::Exit(14),
    );
}

#[test]
fn field_replacement_drops_the_old_value() {
    traces_agree(
        &format!(
            "{RESOURCE}class Pair {{ pub a: R; pub b: R; new(a: i32, b: i32) {{ self.a = R.new(a); self.b = R.new(b); }} }}
fn main(): i32 {{ var q = Pair.new(3, 4); q.b = R.new(5); print(0); return q.b.id; }}"
        ),
        "4035",
        Outcome::Exit(5),
    );
}

#[test]
fn failed_field_replacement_drops_the_new_value_and_unwinds() {
    traces_agree(
        &format!(
            "{FAILING}class Pair {{ pub a: R; pub b: R; new(a: i32, b: i32) {{ self.a = R.new(a); self.b = R.new(b); }} }}
fn main(): i32 {{ var q = Pair.new(3, 4); q.b = R.new(5); return 0; }}"
        ),
        "453",
        Outcome::Panic,
    );
}

#[test]
fn failed_constructor_drops_initialized_fields_in_reverse() {
    traces_agree(
        &format!(
            "{RESOURCE}class Triple {{ pub a: R; pub b: R; pub c: R; new(a: i32) {{ self.b = R.new(a); self.a = R.new(a + 1); assert(a == 0); self.c = R.new(9); }} drop() {{ print(8); }} }}
fn main(): i32 {{ let k = R.new(7); let q = Triple.new(3); return 0; }}"
        ),
        "437",
        Outcome::Panic,
    );
}

#[test]
fn unwinding_drops_aggregates_newest_first() {
    traces_agree(
        &format!(
            "{RESOURCE}enum E {{ A(R), B }}
fn main(): i32 {{
    let t = {{R.new(1), R.new(2)}};
    let e = E.A(R.new(3));
    let xs = {{{{R.new(4)}}, {{R.new(5)}}}};
    assert(t[0].id == 2);
    return 0;
}}"
        ),
        "45312",
        Outcome::Panic,
    );
}

#[test]
fn closure_environments_drop_their_captures() {
    traces_agree(
        &format!(
            "{FAILING}interface Read {{ call(self): i32; }}
fn make(n: i32): Read {{ let a = R.new(n); let b = R.new(n + 1); return () => i32 {{ return a.id + b.id; }}; }}
fn main(): i32 {{ let f = make(1); let g = make(5); print(0); return f() + g(); }}"
        ),
        "05612",
        Outcome::Exit(14),
    );
}

#[test]
fn a_second_fault_in_one_aggregate_aborts() {
    traces_agree(
        "class R { pub id: i32; new(id: i32) { self.id = id; } drop() { print(self.id); assert(self.id != 2 && self.id != 3); } }
fn main(): i32 { let t = {R.new(1), R.new(2), R.new(3)}; return 0; }",
        "123",
        Outcome::Abort,
    );
}

#[test]
fn a_fault_while_unwinding_aborts_at_once() {
    traces_agree(
        "class R { pub id: i32; new(id: i32) { self.id = id; } drop() { print(self.id); assert(self.id != 2); } }
fn main(): i32 { let t = {R.new(1), R.new(2), R.new(3)}; assert(t[0].id == 9); return 0; }",
        "12",
        Outcome::Abort,
    );
}

#[test]
fn replacing_an_owned_array_element_drops_each_value_once() {
    traces_agree(&format!("{RESOURCE}fn main(): i32 {{ var t = {{R.new(1), R.new(2)}}; t[0] = R.new(3); print(0); return t[0].id; }}"), "1032", Outcome::Exit(3));
}

#[test]
fn failed_array_element_replacement_leaves_the_element_vacant() {
    traces_agree(&format!("{FAILING}fn main(): i32 {{ var t = {{R.new(4), R.new(2)}}; t[0] = R.new(3); return 0; }}"), "432", Outcome::Panic);
}

#[test]
fn computed_array_element_replacement_reuses_the_selected_slot() {
    traces_agree(&format!("{RESOURCE}fn replace(i: usize): i32 {{ var t = {{R.new(1), R.new(2)}}; t[i] = R.new(3); t[i] = R.new(5); return t[i].id; }} fn main(): i32 {{ return replace(1); }}"), "2315", Outcome::Exit(5));
}

#[test]
fn computed_array_element_replacement_unwinds_the_selected_slot() {
    traces_agree(&format!("{FAILING}fn replace(i: usize): i32 {{ var t = {{R.new(1), R.new(4)}}; t[i] = R.new(3); return 0; }} fn main(): i32 {{ return replace(1); }}"), "431", Outcome::Panic);
}

#[test]
fn computed_array_element_replacement_checks_bounds_before_writing() {
    traces_agree(&format!("{RESOURCE}fn replace(i: usize): i32 {{ var t = {{R.new(1), R.new(2)}}; t[i] = R.new(3); return 0; }} fn main(): i32 {{ return replace(2); }}"), "12", Outcome::Bounds);
}

#[test]
fn computed_move_returns_the_owner_and_skips_its_slot() {
    let source = format!(
        "{RESOURCE}
fn take(i: usize): R {{ let t = {{R.new(1), R.new(2), R.new(3)}}; return t[i]; }}
fn main(): i32 {{ let r = take(1); print(0); return r.id; }}"
    );
    traces_agree(&source, "1302", Outcome::Exit(2));
}

#[test]
fn out_of_bounds_move_leaves_all_elements_live() {
    let source = format!(
        "{RESOURCE}
fn take(i: usize): R {{ let t = {{R.new(1), R.new(2)}}; return t[i]; }}
fn main(): i32 {{ let r = take(2); return r.id; }}"
    );
    traces_agree(&source, "12", Outcome::Bounds);
}

#[test]
fn replacing_a_tuple_field_drops_the_old_owner() {
    let source = format!(
        "{RESOURCE}
fn main(): i32 {{
    var t = (R.new(1), 7, R.new(2));
    t.2 = R.new(3);
    print(0);
    return t.1 + t.2.id;
}}"
    );
    traces_agree(&source, "2013", Outcome::Exit(10));
}

#[test]
fn failed_tuple_replacement_unwinds_without_revisiting_the_field() {
    let source = format!(
        "{FAILING}
fn main(): i32 {{
    var t = (R.new(1), 7, R.new(4));
    t.2 = R.new(3);
    return 0;
}}"
    );
    traces_agree(&source, "431", Outcome::Panic);
}

#[test]
fn nested_replacements_preserve_sibling_resources() {
    let source = format!(
        "{RESOURCE}
fn main(): i32 {{
    var t = (7, {{(R.new(1), R.new(2)), (R.new(3), R.new(4))}});
    t.1[0].1 = R.new(5);
    t.1[1].0 = R.new(6);
    t.1[0].1 = R.new(8);
    print(0);
    return t.1[0].1.id;
}}"
    );
    traces_agree(&source, "23501864", Outcome::Exit(8));
}

#[test]
fn failed_nested_replacement_skips_only_the_failed_slot() {
    let source = format!(
        "{FAILING}
fn main(): i32 {{
    var t = (7, {{(R.new(1), R.new(4)), (R.new(2), R.new(3))}});
    t.1[0].1 = R.new(5);
    return 0;
}}"
    );
    traces_agree(&source, "45123", Outcome::Panic);
}
