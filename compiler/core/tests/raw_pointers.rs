use clust_core::{check::check, hir, interpret, mir, rust};
use clust_frontend::{source::SourceId, testing::parse_ir as parse};
use clust_semantics::OverflowChecks;

fn checked(source: &str) -> Result<hir::Program, Vec<String>> {
    let parsed = parse(SourceId(0), source);
    assert!(
        parsed.diagnostics.is_empty(),
        "{source}: {:?}",
        parsed.diagnostics
    );
    check(&parsed.module.unwrap()).map_err(|e| e.into_iter().map(|e| e.code.to_owned()).collect())
}

#[path = "raw_pointers/raw_scalar_operations_match.rs"]
mod raw_scalar_operations_match;
#[path = "raw_pointers/reference_interpreters_diagnose_dangling.rs"]
mod reference_interpreters_diagnose_dangling;

#[test]
fn internal_pointer_operations_check_access_and_scope() {
    for (source, code) in [
        ("fn f() {let n=1;let p=&n;}", "E0500"),
        ("fn f() {var n=1;let p=&var n;}", "E0500"),
        ("fn f() {let n=1;unsafe* {let p=&var n;}}", "E0317"),
        (
            "fn f() {var n=1;unsafe* {let p=&var n;} let q=&n;}",
            "E0500",
        ),
        ("fn f(p: *i32) {unsafe* {p.* = 1;}}", "E0503"),
        ("fn f(p: *i32): i32 {return p.*;}", "E0500"),
        ("fn f(p: *i32): i32 {unsafe* {return *p;}}", "E0502"),
        ("fn f(p: var *i32) {unsafe* {p.* = 1;} p.* = 2;}", "E0500"),
    ] {
        let parsed = clust_frontend::testing::parse(SourceId(0), source);
        let errors = check(&parsed.module.expect(source)).expect_err(source);
        assert!(
            errors.iter().any(|error| error.code == code),
            "{source}: {errors:?}"
        );
    }
    let source = "fn f(read: *i32, write: var *i32) {} fn main(): i32 {var n=1;unsafe* {let p=&var n; p.*=7;let q=&n;return q.*;}}";
    let parsed = clust_frontend::testing::parse(SourceId(0), source);
    assert!(check(&parsed.module.expect(source)).is_ok());
}
