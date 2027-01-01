use clust_core::{check::check, hir::Value, interpret, mir};
use clust_frontend::{parser::parse_application, source::SourceId};
use clust_semantics::OverflowChecks;

fn run(source: &str, expected: i128) {
    let parsed = parse_application(SourceId(0), source);
    assert!(parsed.diagnostics.is_empty(), "{:?}", parsed.diagnostics);
    let p = check(&parsed.module.unwrap()).unwrap();
    let m = mir::lower(&p);
    for result in [
        interpret::execute(&p, p.main.unwrap(), vec![], OverflowChecks::Checked, 100000).unwrap(),
        mir::interpret::execute(&m, m.main.unwrap(), vec![], OverflowChecks::Checked, 100000)
            .unwrap(),
    ] {
        let Value::Integer(n) = result else {
            panic!("expected integer")
        };
        assert_eq!(n.signed_value(), Some(expected));
    }
}

#[test]
fn aggregate_assignment() {
    for (attr, expected) in [("", 9), ("[Copy]", 1), ("[Clone]", 9), ("[Clone, Copy]", 1)] {
        run(
            &format!(
                "{attr} struct Row {{
          pub id: i32; new(id: i32) {{ self.id = id; }}
          pub fn get(self): i32 {{ return self.id; }}
        }}
        fn main(): i32 {{
          var a = Row.new(1);
          var b = a;
          b.id = 9;
          return a.get();
        }}"
            ),
            expected,
        );
    }
}

#[test]
fn struct_interface_and_brackets() {
    run(
        "interface Read { fn get(self): i32; }
    struct Row: Read { new() {} pub fn get(self): i32 { return 2; } }
    fn read(value: Read): i32 { return value.get(); }
    fn main(): i32 { let v = [1, read(Row.new())]; return v[1]; }",
        2,
    );
}

#[test]
fn struct_cannot_inherit_or_be_a_base() {
    for (base, child) in [("class", "struct"), ("struct", "class")] {
        let text = format!(
            "{base} A {{ new() {{}} }} {child} B: A {{ new() {{ super.new(); }} }} fn main() {{}}"
        );
        let p = parse_application(SourceId(0), &text);
        let errors = check(&p.module.unwrap()).unwrap_err();
        assert!(format!("{errors:?}").contains("E0410"), "{errors:?}");
    }
}

#[test]
fn read_only_parameter_cannot_be_promoted_or_shadowed_mutably() {
    for statement in ["var n;", "var n = n;"] {
        let text =
            format!("fn f(n:i32):i32 {{ {statement} return n; }} fn main():i32 {{ return f(1); }}");
        let p = parse_application(SourceId(0), &text);
        let errors = check(&p.module.unwrap()).unwrap_err();
        assert!(format!("{errors:?}").contains("E0317"));
    }
}

#[test]
fn independent_generic_capabilities() {
    for attr in ["", "[Clone]", "[Copy]", "[Clone, Copy]"] {
        for bound in ["Clone", "Copy"] {
            let text = format!(
                "{attr} struct Row {{ new() {{}} }}
                fn accept<T: {bound}>(x: T): i32 {{ return 1; }}
                fn forward<U: {bound}>(x: U): i32 {{ return accept(x); }}
                fn main(): i32 {{ return forward(Row.new()); }}"
            );
            let parsed = parse_application(SourceId(0), &text);
            let result = check(&parsed.module.unwrap());
            if bound == "Clone" || attr.contains(bound) {
                result.unwrap();
            } else {
                let errors = result.unwrap_err();
                assert!(format!("{errors:?}").contains("E0373"), "{errors:?}");
            }
        }
    }
}

#[test]
fn string_literal_satisfies_both_constraints() {
    run(
        "fn accept<T: Copy & Clone>(value: T): i32 { return 7; }
         fn text(): string { return \"hello\"; }
         fn main(): i32 { return accept(text()); }",
        7,
    );
}

#[test]
fn explicit_copy_requires_copyable_fields() {
    for definition in [
        "[Copy] struct Outer { value: Row; new(x: Row) { self.value = x; } }",
        "[Copy] enum Outer { Data(Row) }",
    ] {
        let text = format!("[Clone] struct Row {{ new() {{}} }} {definition} fn main() {{}}");
        let p = parse_application(SourceId(0), &text);
        let errors = check(&p.module.unwrap()).unwrap_err();
        assert!(format!("{errors:?}").contains("E0373"), "{errors:?}");
    }
}

#[test]
fn arrays_alias_and_explicit_copies_are_independent() {
    run(
        "fn main(): i32 {
        var a = [1, 2];
        var b = a;
        b[0] = 4;
        var c = a.copy();
        c[0] = 8;
        return a[0] * 10 + c[0];
    }",
        48,
    );
}

#[test]
fn array_assignment_and_copy_require_different_capabilities() {
    for text in [
        "fn accept<T: Clone>(x: T) {} fn main() { accept([1, 2]); }",
        "fn accept<T: Clone>(x: T) {}
         fn forward<U: Copy>(x: U) { accept(x); }
         fn main() { forward(1); }",
    ] {
        let p = parse_application(SourceId(0), text);
        check(&p.module.unwrap()).unwrap();
    }
    for text in [
        "[Clone] struct Row { new() {} }
         fn main() { let rows = [Row.new()]; let other = rows.copy(); }",
        "fn accept<T: Copy>(x: T) {}
         fn forward<U: Clone>(x: U) { accept(x); }
         fn main() { forward(1); }",
    ] {
        let p = parse_application(SourceId(0), text);
        let errors = check(&p.module.unwrap()).unwrap_err();
        assert!(
            format!("{errors:?}").contains("E0373"),
            "{text}: {errors:?}"
        );
    }
}

#[test]
fn infer_capture_mutation_on_let_closures() {
    run(
        "fn main(): i32 {
        var count = 0;
        let increment = () => { count += 1; };
        increment();
        increment();
        return count;
    }",
        2,
    );
}

#[test]
fn synchronous_callers_reject_async_even_without_physical_waits() {
    let p = parse_application(
        SourceId(0),
        "fn get(): async i32 { return 7; } fn main(): i32 { return get(); }",
    );
    let errors = check(&p.module.unwrap()).unwrap_err();
    assert!(format!("{errors:?}").contains("E0950"));
}

#[test]
fn equality_compares_fields_and_active_payloads() {
    run(
        "[Eq] struct Pair { x: i32; y: i32; new(x:i32, y:i32) { self.x=x; self.y=y; } }
        [Eq] enum Message { Empty, Value(i32) }
        fn main(): i32 {
            let a = Pair.new(1,2);
            let b = Pair.new(1,2);
            assert(a == b);
            assert(a != Pair.new(1,3));
            assert(Message.Empty != Message.Value(0));
            assert(Message.Value(4) == Message.Value(4));
            assert(Message.Value(4) != Message.Value(5));
            return 7;
        }",
        7,
    );
}

#[test]
fn never_requires_divergence() {
    for text in [
        "fn stop(): ! {}",
        "fn stop(): async ! { return; }",
        "fn stop(): ! { loop { break; } }",
    ] {
        let p = parse_application(SourceId(0), text);
        assert!(check(&p.module.unwrap()).is_err(), "{text}");
    }
    run("fn stop(): ! { loop {} } fn serve(): async ! { loop { yield_now(); } } fn main(): i32 { return 7; }",7);
}

#[test]
fn string_byte_access() {
    run("fn read(s: string): i32 { return (s.len() as i32) + (s.at(0) as i32); } fn main(): i32 { return read(\"Aé\"); }",68);
}

#[test]
fn string_equality_is_byte_exact() {
    run(
        r#"[Eq] struct Label { text: string; new(s: string) { self.text = s; } }
        fn same(a: string, b: string): bool { return a == b; }
        fn main(): i32 {
            assert(same("", ""));
            assert(!same("a", "ab"));
            assert(Label.new("é") == Label.new("é"));
            assert(Label.new("ab") != Label.new("ac"));
            return 9;
        }"#,
        9,
    );
}

#[test]
fn shared_local_snapshots_and_scalar_edits() {
    run(
        "fn main(): i32 {
        let stats = shared { requests: 0u64, errors: 0u64 };
        let failed = true;
        stats.edit(s => { s.requests += 1; if failed { s.errors += 1; } });
        let old = stats.read(s => s.requests);
        stats.edit(s => { s.requests += 3; });
        let count: shared i32 = shared 6;
        count.edit(c => { c += 2; });
        assert(old == 1u64);
        assert(stats.read(s => s.requests + s.errors) == 5u64);
        return count.read(c => c);
    }",
        8,
    );
}

#[test]
fn shared_rejects_effects_and_escape() {
    for statement in [
        "x.edit(s => { y = s; });",
        "x.edit(s => { y += 1; });",
        "x.edit(s => { s = external(); });",
        "x.edit(s => { s = x.read(t => t); });",
        "x.edit(s => { loop {} });",
        "x.edit(s => { return s; });",
        "x.read(s => s = 1);",
        "x.read(s => s) = 2;",
    ] {
        let source = format!("fn external(): i32 {{ print(1); return 1; }} fn main(): i32 {{ var y = 0; let x = shared 1; {statement} return y; }}");
        let p = parse_application(SourceId(0), &source);
        assert!(
            !p.diagnostics.is_empty() || check(&p.module.unwrap()).is_err(),
            "{statement}"
        );
    }
}

#[test]
fn explicit_copy_without_clone() {
    run(
        "[Copy] struct Row { pub id: i32; new(n: i32) { self.id = n; } }
        fn main(): i32 {
            var a = [Row.new(3)];
            var b = a.copy();
            b[0].id = 7;
            return a[0].id * 10 + b[0].id;
        }",
        37,
    );
}

#[test]
fn string_indices_are_utf8_bytes() {
    run(
        r#"fn main(): i32 { let s: string = "é"; return (s[0] as i32) + (s[1] as i32); }"#,
        364,
    );
}

#[test]
fn shared_handles_preserve_one_snapshot() {
    run(
        "fn update(stats: shared {requests:u64, errors:u64}) {
        stats.edit(s => { s.requests += 2; s.errors += 1; });
    }
    fn main(): i32 {
        let stats = shared {requests:0u64, errors:0u64};
        let alias = stats;
        update(alias);
        let old = alias.read(s => s.requests);
        update(stats);
        return (old + stats.read(s => s.requests + s.errors)) as i32;
    }",
        8,
    );
}

#[test]
fn string_slice_keeps_utf8_boundaries() {
    run(
        r#"fn main(): i32 {
        let s: string = "AéZ";
        let part = s.copy().slice(1,3);
        assert(part == "é");
        assert(s.starts_with("Aé"));
        assert(s.ends_with("éZ"));
        assert(!s.ends_with("longer"));
        assert(s.slice(4,4).is_empty());
        return s.byte_at(3) as i32;
    }"#,
        90,
    );
    for range in ["0,2", "2,3", "3,1", "0,5"] {
        let text = format!(r#"fn main(): i32 {{ return "AéZ".slice({range}).len() as i32; }}"#);
        let parsed = parse_application(SourceId(0), &text);
        let p = check(&parsed.module.unwrap()).unwrap();
        let m = mir::lower(&p);
        for result in [
            interpret::execute(&p, p.main.unwrap(), vec![], OverflowChecks::Checked, 100000),
            mir::interpret::execute(&m, m.main.unwrap(), vec![], OverflowChecks::Checked, 100000),
        ] {
            assert_eq!(result.unwrap_err().kind, interpret::TrapKind::Bounds);
        }
    }
}

#[test]
fn shared_bool_and_mixed_fields() {
    run(
        "fn toggle(flag: shared bool, stats: shared {ready:bool, count:i32}) {
            flag.edit(s => { s = true; });
            stats.edit(s => { s.ready = true; s.count += 2; });
        }
        fn main(): i32 {
            let flag = shared false;
            let stats = shared {ready:false, count:1};
            toggle(flag, stats);
            assert(flag.read(v => v));
            assert(stats.read(s => s.ready));
            return stats.read(s => s.count);
        }",
        3,
    );
}

#[test]
fn shared_rejects_mismatched_handles_and_string_rejects_writes() {
    for source in [
        "fn f(s: shared i32) {} fn main(){ f(1); }",
        "fn f(s: shared u64) {} fn main(){ let v=shared 1; f(v); }",
        "fn f(s: shared {a:i32}) {} fn main(){ let v=shared {b:1}; f(v); }",
        r#"fn main(){ var text: string = "hello"; text[0] = 4; }"#,
    ] {
        let p = parse_application(SourceId(0), source);
        assert!(p.diagnostics.is_empty(), "{:?}", p.diagnostics);
        assert!(check(&p.module.unwrap()).is_err(), "{source}");
    }
}

#[test]
fn shared_checks_the_entire_callback_call_graph() {
    run(
        "fn inc(n:i32):i32 {return n+1;}
        fn twice(n:i32):i32 {return inc(inc(n));}
        fn main():i32 { let n=shared 1; n.edit(v=>{v=twice(v);});return n.read(v=>inc(v)); }",
        4,
    );
    for body in ["print(n);return n;", "return outer(n);", "loop {}"] {
        let text=format!("fn leaf(n:i32):i32 {{ {body} }} fn outer(n:i32):i32 {{return leaf(n);}} fn main():i32 {{let n=shared 0;n.edit(v=>{{v=outer(v);}});return n.read(v=>v);}}");
        let p = parse_application(SourceId(0), &text);
        assert!(p.diagnostics.is_empty(), "{:?}", p.diagnostics);
        let errors = check(&p.module.unwrap()).unwrap_err();
        assert!(
            errors.iter().any(|e| e.message.contains("pure")),
            "{errors:?}"
        );
    }
}

#[test]
fn structural_cloning_preserves_the_original() {
    run(
        "class Row { pub id:i32; new(id:i32) { self.id=id; } }
        fn duplicate<T>(value:T):T { return value.clone(); }
        fn main():i32 {
            var a=Row.new(3);
            var b=duplicate(a);
            b.id=7;
            return a.id*10+b.id;
        }",
        37,
    );
    run(
        "struct Row { pub id:i32; new(id:i32) { self.id=id; } }
        fn main():i32 {
            var a=[Row.new(3)];
            var b=a.clone();
            b[0].id=7;
            return a[0].id*10+b[0].id;
        }",
        37,
    );
}
