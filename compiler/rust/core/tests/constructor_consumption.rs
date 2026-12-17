use clust_core::{check::check_verified, hir::Value, interpret, mir};
use clust_frontend::{parser::parse_application, source::SourceId};
use clust_semantics::OverflowChecks;

const TYPES: &str = "
    class Item { pub n:i32; new(n:i32){ self.n=n; } }
    class Boxed { pub item:Item; new(item:Item){ self.item=item; } }
";

fn program(source: &str) -> clust_frontend::ast::Module {
    let parsed = parse_application(SourceId(0), source);
    assert!(parsed.diagnostics.is_empty(), "{:?}", parsed.diagnostics);
    parsed.module.unwrap()
}

fn run(source: &str, expected: i128) {
    let (typed, checked) = check_verified(&program(source)).unwrap();
    let graph = checked.into_program();
    for result in [
        interpret::execute(
            &typed,
            typed.main.unwrap(),
            vec![],
            OverflowChecks::Checked,
            100000,
        )
        .unwrap(),
        mir::interpret::execute(
            &graph,
            graph.main.unwrap(),
            vec![],
            OverflowChecks::Checked,
            100000,
        )
        .unwrap(),
    ] {
        let Value::Integer(value) = result else {
            panic!("expected an integer")
        };
        assert_eq!(value.signed_value(), Some(expected));
    }
}

#[test]
fn constructors_forward_owners_through_ordinary_calls_in_either_order() {
    let wrap = "fn wrap(v:Item):Boxed{return Boxed.new(v);}";
    let relay = "fn relay(v:Item):Boxed{return wrap(v);}";
    let main = "fn main():i32{let b=relay(Item.new(17));return b.item.n;}";
    for order in [
        format!("{TYPES}{wrap}{relay}{main}"),
        format!("{main}{relay}{wrap}{TYPES}"),
    ] {
        run(&order, 17);
    }
}

#[test]
fn only_the_stored_constructor_argument_is_consumed() {
    for (params, args) in [
        ("keep:Item,read:Item", "keep,read"),
        ("read:Item,keep:Item", "read,keep"),
    ] {
        run(&format!("{TYPES}
            class Pair {{ pub item:Item; pub n:i32; new({params}){{self.n=read.n;self.item=keep;}} }}
            fn make(keep:Item,read:Item):Pair {{return Pair.new({args});}}
            fn main():i32 {{let a=Item.new(2);let alias=a;let b=make(Item.new(7),alias);return b.item.n+b.n+a.n;}}"),11);
    }
}

#[test]
fn a_borrow_cannot_supply_a_consumed_constructor_argument() {
    for expr in ["Boxed.new(alias)", "wrap(alias)"] {
        let source = format!(
            "{TYPES}
            fn wrap(v:Item):Boxed{{return Boxed.new(v);}}
            fn main():i32{{let a=Item.new(2);let alias=a;let b={expr};return b.item.n;}}"
        );
        let errors = check_verified(&program(&source))
            .err()
            .expect("rejected borrow");
        assert!(
            errors.iter().any(|d| d.code == "NMM_NO_OWNER_TOKEN"),
            "{errors:?}"
        );
    }
}

#[test]
fn generic_constructors_propagate_the_concrete_owner_requirement() {
    run(
        &format!(
            "{TYPES}
        class Holder<T>{{pub value:T; new(v:T){{self.value=v;}}}}
        fn wrap<T>(v:T):Holder<T>{{return Holder<T>.new(v);}}
        fn main():i32{{let b=wrap(Item.new(23));return b.value.n;}}"
        ),
        23,
    );
}

#[test]
fn an_explicit_mutable_parameter_cannot_be_forwarded_to_an_owner_slot() {
    let source = format!("{TYPES}fn wrap(var item:Item):Boxed{{return Boxed.new(item);}}");
    let errors = check_verified(&program(&source))
        .err()
        .expect("rejected mutable parameter");
    assert!(errors.iter().any(|d| d.code == "E0398"), "{errors:?}");
}
