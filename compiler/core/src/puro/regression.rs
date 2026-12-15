use super::*;
use crate::hir::Value;
use clust_frontend::{parser::parse_application, source::SourceId};
use clust_semantics::{Integer, IntegerType, OverflowChecks::*};

fn verify(text: &str) -> Verified {
    let parsed = parse_application(SourceId(0), text);
    assert!(parsed.diagnostics.is_empty(), "{:?}", parsed.diagnostics);
    crate::check::check_verified(&parsed.module.unwrap())
        .unwrap()
        .1
}

fn kernel(size: usize) -> String {
    format!(
        "fn sum(seed:u64):u64 {{
        var data = [{}];
        var i:usize = 0;
        var state=seed;
        while i < {size} {{
            state=state*17+1;
            data[i]=state;
            i+=1;
        }}
        var total:u64=0;
        var j:usize=0;
        while j < {size} {{ total+=data[j]; j+=1; }}
        return total;
    }}
    fn main():i32 {{ return sum(1) as i32; }}",
        vec!["seed"; size.max(1)].join(",")
    )
}

#[test]
fn fusion_validates_each_index_and_preserves_wrapping_results() {
    for n in [0, 1, 8, 64, 128] {
        let v = verify(&kernel(n));
        let p = Experiment::run(&v, Wrapping, true, true);
        let id = v
            .program()
            .functions
            .iter()
            .position(|f| f.name.ends_with("sum"))
            .unwrap();
        let physical = p
            .physical
            .as_ref()
            .unwrap_or_else(|| panic!("{}", p.explanation));
        for seed in [0, 1, 17, u64::MAX] {
            let eval = |program| {
                mir::interpret::execute(
                    program,
                    id,
                    vec![Value::Integer(Integer::from_bits(
                        IntegerType::U64,
                        seed as u128,
                    ))],
                    Wrapping,
                    50000,
                )
                .unwrap()
            };
            assert_eq!(eval(v.program()), eval(physical));
        }
    }
}

#[test]
fn checked_mode_and_analysis_preserve_the_original_module() {
    let v = verify(&kernel(4));
    for (mode, enabled) in [(Checked, true), (Wrapping, false)] {
        let p = Experiment::run(&v, mode, enabled, true);
        assert!(p.physical.is_none());
        assert_eq!(
            p.emit(&[]).unwrap().ir,
            crate::llvm::emit(v.program(), mode).unwrap()
        );
    }
}

#[test]
fn decline_wrong_result_lost_effect_unknown_control_and_out_of_bounds() {
    for text in [
        kernel(4).replace("return total;", "return total+1;"),
        kernel(4).replace("return total;", "return total+data[1];"),
        kernel(4).replace("data[i]=state;", "println(state);data[i]=state;"),
        kernel(4).replace("j < 4", "j < 5"),
        kernel(4).replace("total+=data[j]", "total+=data[3-j]"),
        kernel(4).replace("var total", "if seed < 10 {return seed;} var total"),
        kernel(4).replace("i+=1;", "i+=0;"),
    ] {
        let v = verify(&text);
        let p = Experiment::run(&v, Wrapping, true, false);
        assert!(p.physical.is_none(), "{text}");
    }
}

#[test]
fn field_demands_join_at_branches_and_calls_remain_observable() {
    let v = verify(
        "fn f(n:i32):i32 {let pair=(n,2); if n==0 {return pair.0;} return pair.1;}
        fn main():i32 {return f(1);}",
    );
    let p = Experiment::run(&v, Checked, false, true);
    assert!(
        p.explanation.contains("pair: Fields(3)"),
        "{}",
        p.explanation
    );
    assert!(p.explanation.contains(": Call "));
}

#[test]
fn recursive_calls_do_not_disappear_when_their_result_is_unused() {
    let v = verify(
        "fn recurse(n:i32):i32 {if n==0 {return 1;} return recurse(n-1);}
        fn main():i32 {let unused=recurse(2); return 0;}",
    );
    let p = Experiment::run(&v, Checked, true, true);
    assert!(p.explanation.matches(": Call ").count() >= 2);
    assert!(p.physical.is_none());
}
