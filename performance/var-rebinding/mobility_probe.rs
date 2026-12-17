//! Prints task mobility for each function. Copy into compiler/rust/core/tests/ and run
//! `cargo test -p clust-core --test mobility_probe -- --nocapture`.
use clust_core::{check::check, mir};
use clust_frontend::{parser::parse_application, source::SourceId};

fn report(label: &str, text: &str) {
    let parsed = parse_application(SourceId(0), text);
    let program = check(&parsed.module.unwrap()).unwrap();
    let lowered = mir::lower(&program);
    let effects = mir::suspension::infer(&lowered);
    let movable = mir::suspension::movable_tasks(&lowered, &effects);
    for (f, m) in lowered.functions.iter().zip(&movable) {
        let views = f.locals.iter().filter(|l| l.view.is_some()).map(|l| l.name.clone()).collect::<Vec<_>>();
        println!("{label}: {} movable={m} views={views:?}", f.name);
    }
}

#[test]
fn probe() {
    report("readonly", "fn spin(n: u64): u64 { var s: u64 = 0; var i: u64 = 0; while i < n { s += i; i += 1; } return s; } fn main(): i32 { return spin(10) as i32; }");
    report("promote", "fn spin(n: u64): u64 { var n; var s: u64 = 0; while n > 0 { s += n; n -= 1; } return s; } fn main(): i32 { return spin(10) as i32; }");
    report("shadow", "fn spin(n: u64): u64 { var m = n; var s: u64 = 0; while m > 0 { s += m; m -= 1; } return s; } fn main(): i32 { return spin(10) as i32; }");
    report("writeback", "fn spin(var n: u64): u64 { var s: u64 = 0; while n > 0 { s += n; n -= 1; } return s; } fn main(): i32 { var t: u64 = 10; return spin(t) as i32; }");
}
