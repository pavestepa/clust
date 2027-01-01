use clust_core::{
    check::check_clust,
    mir::{self, suspension},
};
use clust_frontend::{parser::parse, source::SourceId};

#[test]
fn declared_async_effect_propagates_even_without_a_wait() {
    let parsed = parse(
        SourceId(0),
        "fn value(): async i32 {return 7;} fn main(): async {assert(value()==7);}",
    );
    assert!(parsed.diagnostics.is_empty(), "{:?}", parsed.diagnostics);
    let program = mir::lower(&check_clust(&parsed.module.unwrap()).unwrap());
    assert!(suspension::infer(&program).iter().all(|effect| *effect));
}

#[test]
fn suspension_propagates_to_callers_but_not_pure_callees() {
    let parsed = parse(
        SourceId(0),
        r#"
fn direct(n:i32) -> i32 {return n+1;}
fn first(n:i32): async i32 {if n==0 {yield_now();return direct(n);} return second(n-1);}
fn second(n:i32): async i32 {return first(n);}
fn main(): async i32 {return second(2);}
"#,
    );
    assert!(parsed.diagnostics.is_empty(), "{:?}", parsed.diagnostics);
    let program = check_clust(&parsed.module.unwrap()).unwrap();
    let mut program = mir::lower(&program);
    let effects = suspension::infer(&program);
    for (id, function) in program.functions.iter().enumerate() {
        assert_eq!(
            effects[id],
            !function.name.starts_with("direct"),
            "{}",
            function.name
        );
    }
    assert!(effects[program.main.unwrap()]);

    // Remove declaration seeds to test propagation from the wait alone.
    // The recursive callers must still suspend and the pure leaf must not.
    for f in &mut program.functions {
        f.async_effect = false;
    }
    assert_eq!(suspension::infer(&program), effects);
}
