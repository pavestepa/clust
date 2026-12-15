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
        let p = PhysicalPlan::build(&v, Wrapping, Mode::Optimize, true);
        let id = v
            .program()
            .functions
            .iter()
            .position(|f| f.name.ends_with("sum"))
            .unwrap();
        let physical = p
            .physical
            .as_ref()
            .unwrap_or_else(|| panic!("{}", p.explanation))
            .program();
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
    for (mode, policy) in [(Checked, Mode::Optimize), (Wrapping, Mode::Analyze)] {
        let p = PhysicalPlan::build(&v, mode, policy, true);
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
        let p = PhysicalPlan::build(&v, Wrapping, Mode::Optimize, false);
        assert!(p.physical.is_none(), "{text}");
    }
}

#[test]
fn field_demands_join_at_branches_and_calls_remain_observable() {
    let v = verify(
        "fn f(n:i32):i32 {let pair=(n,2); if n==0 {return pair.0;} return pair.1;}
        fn main():i32 {return f(1);}",
    );
    let p = PhysicalPlan::build(&v, Checked, Mode::Analyze, true);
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
    let p = PhysicalPlan::build(&v, Checked, Mode::Optimize, true);
    assert!(p.explanation.matches(": Call ").count() >= 2);
    assert!(p.physical.is_none());
}

#[test]
fn compact_layout_flows_through_recursive_calls_and_shared_consumers() {
    let v = verify(
        "fn first(p:(i32,i32,i32),n:i32):i32 {if n==0 {return p.0;} return second(p,n-1);}
        fn second(p:(i32,i32,i32),n:i32):i32 {if n==0 {return p.2;} return first(p,n-1);}
        fn main():i32 {let value=(1,2,3); return first(value,2)+first(value,1);}",
    );
    let p = PhysicalPlan::build(&v, Checked, Mode::Optimize, true);
    assert!(
        p.explanation.contains("value: Fields(5)"),
        "{}",
        p.explanation
    );
    let physical = p.physical.as_ref().unwrap().program();
    let main = physical.main.unwrap();
    let eval = |program| mir::interpret::execute(program, main, vec![], Checked, 1000).unwrap();
    assert_eq!(eval(v.program()), eval(physical));
    let ir = p.emit(&[]).unwrap().ir;
    assert!(!ir.contains("{ i32, i32, i32 }"));
    assert!(ir.contains("{ i32, i32 }"));
}

#[test]
fn tuple_abi_stays_fixed_for_indirect_calls_and_mutation() {
    for source in [
        "fn get(p:(i32,i32)):i32 {return p.1;} fn main():i32 {let g=get; return g((2,3));}",
        "fn main():i32 {var pair=(1,2);pair.0=3;return pair.0;}",
        "fn main():i32 {let pair=(1,2);return pair.0+pair.1;}",
    ] {
        let v = verify(source);
        let p = PhysicalPlan::build(&v, Checked, Mode::Optimize, true);
        assert!(p.physical.is_none(), "{}", p.explanation);
    }
}

#[test]
fn factory_result_uses_one_layout_across_all_returns_and_callers() {
    let v = verify(
        "fn factory(n:i32):(i32,i32,i32) {if n==0 {return (1,2,3);}return (4,5,6);}
        fn forward(n:i32):(i32,i32,i32) {return factory(n);}
        fn main():i32 {let a=forward(0);let b=factory(1);return a.1+b.1;}",
    );
    let plan = PhysicalPlan::build(&v, Checked, Mode::Optimize, true);
    assert!(
        plan.explanation
            .contains("factory result: compact tuple fields 0x2"),
        "{}",
        plan.explanation
    );
    let physical = plan.physical.as_ref().unwrap().program();
    let eval = |program| {
        mir::interpret::execute(program, physical.main.unwrap(), vec![], Checked, 1000).unwrap()
    };
    assert_eq!(eval(v.program()), eval(physical));
    assert!(!plan.emit(&[]).unwrap().ir.contains("{ i32, i32, i32 }"));
}

#[test]
fn reusable_evidence_covers_only_the_checked_graph() {
    for (source, unchanged) in [
        ("fn main():i32 {return 1;}", true),
        (
            "fn bump(var n:i32){n+=1;} fn main():i32 {var n=0;bump(n);return n;}",
            false,
        ),
    ] {
        let checked = verify(source);
        assert_eq!(checked.unchanged_for_llvm(), unchanged);
        let reference = crate::llvm::emit_module(checked.program(), Checked, &[]).unwrap();
        let reused = crate::llvm::emit_verified(&checked, Checked, &[]).unwrap();
        assert_eq!(reused.ir, reference.ir);
        let mut raw = checked.into_program();
        raw.functions[0].entry = usize::MAX;
        assert!(mir::verify::verify(&raw).is_err());
    }
}

#[test]
fn inline_arithmetic_needs_literal_limits_at_every_call() {
    let source="fn div(n:u32,d:u32):u32{return n / d;} fn test(k:u32):u32{return div(k,4)+div(k,8);} fn main():i32{return test(64) as i32;}";
    for (text, expected) in [
        (source.to_owned(), true),
        (source.replace("k,8", "k,k"), false),
    ] {
        let checked = verify(&text);
        let plan = PhysicalPlan::build(&checked, Checked, Mode::Optimize, true);
        assert_eq!(
            plan.explanation.contains("literal arithmetic"),
            expected,
            "{}",
            plan.explanation
        );
    }
}

#[test]
fn verified_emission_plans_by_default_and_preserves_a_baseline() {
    let v = verify(&kernel(8));
    let emit = |mode| {
        PhysicalPlan::build(&v, Wrapping, mode, false)
            .emit(&[])
            .unwrap()
            .ir
    };
    let default = crate::llvm::emit_verified(&v, Wrapping, &[]).unwrap().ir;
    let off = emit(Mode::Off);
    assert_eq!(default, emit(Mode::Optimize));
    assert_ne!(default, off);
    assert_eq!(off, emit(Mode::Analyze));
    assert_eq!(off, crate::llvm::emit(v.program(), Wrapping).unwrap());
}

#[test]
fn rejected_llvm_plan_restores_the_original_verified_program() {
    let v = verify(&kernel(8));
    let mut plan = PhysicalPlan::build(&v, Wrapping, Mode::default(), false);
    let baseline = crate::llvm::emit(v.program(), Wrapping).unwrap();
    assert!(plan.physical.is_some());
    assert_ne!(plan.emit(&[]).unwrap().ir, baseline);

    // A scalar entry point cannot implement a byte search. LLVM must discard
    // the whole plan, including the valid reduction on the physical graph.
    plan.bytes.insert(v.program().main.unwrap(), BytePlan::Find);
    assert_eq!(plan.emit(&[]).unwrap().ir, baseline);
}
