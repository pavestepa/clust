//! The native driver and the Rust frontend must agree, independently of PURO.
use std::{fs, process::Command};

fn verify(source: &str, expected: Result<(i32, &str), &str>) {
    verify_project(source, &[], expected);
}

fn verify_project(source: &str, modules: &[(&str, &str)], expected: Result<(i32, &str), &str>) {
    let dir = std::env::temp_dir().join(format!(
        "clust-alias-{}-{:?}",
        std::process::id(),
        std::thread::current().id()
    ));
    fs::create_dir(&dir).unwrap();
    for (name, contents) in modules {
        fs::write(dir.join(name), contents).unwrap();
    }
    let path = dir.join("main.cl");
    fs::write(&path, source).unwrap();
    for rust in [false, true] {
        for coli in [false, true] {
            for op in ["check", "emit-llvm", "run"] {
                if op == "run" && expected.is_err() {
                    continue;
                }
                let mut cmd = Command::new(env!("CARGO_BIN_EXE_clust"));
                cmd.env_remove("CLUST_PURO")
                    .arg(op)
                    .arg(&path)
                    .arg("--release");
                if rust {
                    cmd.arg("--by-rust-compile");
                }
                if coli {
                    cmd.arg("--coli-only");
                }
                let out = cmd.output().unwrap();
                let error = String::from_utf8_lossy(&out.stderr);
                match expected {
                    Err(code) => {
                        assert!(
                            !out.status.success() && error.contains(code),
                            "{cmd:?} {error}"
                        );
                    }
                    Ok((exit, trace)) if op == "run" => {
                        assert_eq!(out.status.code(), Some(exit), "{cmd:?} {error}");
                        assert_eq!(out.stdout, trace.as_bytes(), "{cmd:?}");
                    }
                    Ok(_) => assert!(out.status.success(), "{cmd:?} {error}"),
                }
            }
        }
    }
    fs::remove_dir_all(dir).unwrap();
}

const PROGRAM: &str = r#"
class Counter {
    pub value: i32
    new(v: i32) { self.value = v; }
    pub fn inc(var self) { self.value += 1; }
    drop() { println(self.value); }
}
fn relay(c: Counter): Counter { return c; }
fn forward(c: Counter): Counter { return relay(c); }
fn twice(var c: Counter) { c.value = c.value + c.value; }
fn read_write(a: Counter, var b: Counter) { b.value = a.value; }
fn write_read(var a: Counter, b: Counter) { a.value = b.value; }
fn write_both(var a: Counter, var b: Counter) { a.inc(); b.inc(); }
fn main(): i32 {
    var c = Counter.new(4);
    let watch = forward(c);
    // BODY
    return watch.value;
}
"#;

#[test]
fn forwarding_preserves_identity_and_independent_clone() {
    let source = include_str!("../../examples/classes/main.cl")
        .replace("return moved.read()", "foo(counter); return moved.read()")
        + "\nfn foo(var c: Counter) { c.value = c.value + c.value; }\n";
    verify(&source, Ok((22, "")));
    verify(
        &PROGRAM.replace(
            "// BODY",
            "let was = watch.value; twice(c); assert(was == 4);",
        ),
        Ok((8, "8\n")),
    );
    verify(
        &PROGRAM.replace("// BODY", "twice(c); assert(watch.value == 9);"),
        Ok((101, "8\n")),
    );
}

#[test]
fn alternating_writes_and_rebinding_keep_one_drop_per_owner() {
    let code = PROGRAM.replace(
        "// BODY",
        r#"
        var a = c;
        var i = 0;
        while i < 4 {
            if i % 2 == 0 { c.inc(); } else { a.inc(); }
            i += 1;
        }
        assert(watch.value == 8);
        var b = Counter.new(20);
        a = b;
        a.inc();
        c.inc();
        if b.value == 21 { return watch.value; }
        assert(false);
    "#,
    );
    verify(&code, Ok((9, "21\n9\n")));
}

#[test]
fn simultaneous_access_invalidation_and_readonly_promotion_stay_illegal() {
    for stmt in [
        "write_read(c, watch);",
        "read_write(watch, c);",
        "var a = c; write_both(a, c);",
    ] {
        verify(&PROGRAM.replace("// BODY", stmt), Err("E0381"));
    }
    verify(&PROGRAM.replace("// BODY", "watch.inc();"), Err("E0317"));
    verify(
        &PROGRAM.replace("// BODY", "var watch; watch.inc();"),
        Err("E0317"),
    );
}

#[test]
fn forwarding_from_two_possible_parameters_allows_sequential_access() {
    verify(
        &PROGRAM.replace("// BODY", "twice(c); c = Counter.new(5);"),
        Ok((8, "5\n8\n")),
    );
    let ambiguous = PROGRAM
        .replace(
            "let watch = forward(c);",
            "var b = Counter.new(5); let watch = pick(c, b, c.value == 4);",
        )
        .replace("// BODY", "twice(c);")
        + "\nfn pick(a: Counter, b: Counter, flag: bool): Counter { if flag { return b; } return a; }";
    verify(&ambiguous, Ok((5, "5\n8\n")));
}

#[test]
fn writable_indices_and_structural_clones_preserve_owners() {
    let source = r#"
use core.string.String;
class Todo {
    pub title: String
    pub done: bool
    new(name: str) { self.title=String.new(name); self.done=false; }
    pub fn finish(var self) { self.done=true; }
    drop() { println(self.title.len()); }
}
fn index(var n: usize):usize { n += 1; return 0; }
fn dup<T>(value:T):T { return value.clone(); }
fn main():i32 {
    var items: Array<Todo> = [];
    items.push(Todo.new("Read"));
    items.push(Todo.new("Write"));
    var snapshot = dup(items);
    var n:usize=0;
    items[index(n)].finish();
    assert(n==1 && items[0].done && !snapshot[0].done);
    var item = items[1];
    item.finish();
    assert(items[1].done && !snapshot[1].done);
    snapshot[0].title.append("!");
    return items[0].title.len() as i32;
}
"#;
    verify(source, Ok((4, "5\n5\n4\n5\n")));
    verify(
        &source.replace(
            "items[index(n)].finish();",
            "let ro = items; ro[0].finish();",
        ),
        Err("E0317"),
    );
    for method in ["at_mut", "__index_write"] {
        verify(
            &source.replace(
                "items[index(n)].finish();",
                &format!("items.{method}(0).finish();"),
            ),
            Err("E0351"),
        );
    }
}

#[test]
fn assignment_and_explicit_clone_are_distinct() {
    let source = r#"
class Counter {
    pub value: i32
    new(initial: i32) { self.value = initial; }
}
fn main():i32 {
    var a = Counter.new(1);
    var b = a;
    b.value = 9;
    var c = a.clone();
    c.value = 7;
    return a.value;
}
"#;
    verify(source, Ok((9, "")));
    verify(&format!("[Clone] {source}"), Ok((9, "")));
    verify(&format!("[Copy] {source}"), Ok((1, "")));
}

#[test]
fn redundant_clone_is_one_nonfatal_warning_per_source_call() {
    let path = std::env::temp_dir().join(format!("clust-copy-warning-{}.cl", std::process::id()));
    fs::write(
        &path,
        "[Copy] struct Point {pub x:i32; new(x:i32){self.x=x;}}
        fn main():i32 {let p=Point.new(1); var q=p.clone(); q.x=9; return p.x;}",
    )
    .unwrap();
    for rust in [false, true] {
        for operation in ["check", "emit-llvm", "run"] {
            let mut command = Command::new(env!("CARGO_BIN_EXE_clust"));
            command.arg(operation).arg(&path);
            if rust {
                command.arg("--by-rust-compile");
            }
            let out = command.output().unwrap();
            let message = String::from_utf8_lossy(&out.stderr);
            assert_eq!(
                out.status.code(),
                Some(if operation == "run" { 1 } else { 0 }),
                "{message}"
            );
            assert_eq!(message.matches("warning[W0001]").count(), 1, "{message}");
            assert!(!message.contains("error["), "{message}");
        }
    }
    fs::remove_file(path).unwrap();
}

#[test]
fn nested_indices_preserve_mutable_access() {
    verify(
        r#"
class Todo {
    pub done: bool
    new() { self.done = false; }
    pub fn finish(var self) { self.done = true; }
}
fn main(): i32 {
    var items: Array<Array<Todo>> = [];
    var row: Array<Todo> = [];
    row.push(Todo.new());
    items.push(row);
    items[0][0].finish();
    assert(items[0][0].done);
    return 0;
}
"#,
        Ok((0, "")),
    );
}

#[test]
fn explicit_class_clone_gets_fresh_identity_and_cleanup() {
    verify(
        r#"
class Row {
    pub id: i32
    new(id: i32) { self.id = id; }
    drop() { print(self.id); }
}
fn main(): i32 {
    var a = Row.new(5);
    let watch: weak Row = a;
    var b = a.clone();
    assert(!same_identity(a, b));
    assert(watch.is_alive());
    b.id = 7;
    return a.id;
}
"#,
        Ok((5, "75")),
    );
}

fn field_program(body: &str) -> String {
    let (api, _) = PROGRAM.split_once("fn main()").unwrap();
    let holders = r#"
        class Holder {
            pub child: Counter
            new(child: Counter) { self.child = child; }
            pub fn get(self): Counter { return self.child; }
            pub fn replace(var self, item: Counter) { self.child = item; }
        }
        class Outer {
            pub inner: Holder
            new(h: Holder) { self.inner = h; }
        }
        fn inspect(h: Holder): Counter { return forward(h.get()); }
        fn select_child(o: Outer): Counter { return inspect(o.inner); }
        fn wrap(c: Counter): Holder { return make(c); }
        fn make(c: Counter): Holder { return Holder.new(c); }
        fn nest(c: Counter): Outer { return Outer.new(wrap(c)); }
        fn pair(var c: Counter, h: Holder) { c.value += h.child.value; }
        fn reverse(h: Holder, var c: Counter) { c.value += h.child.value; }
    "#;
    format!("{api}{holders}fn main(): i32 {{ {body} }}")
}

#[test]
fn field_paths_survive_multiple_returns_and_sequential_updates() {
    verify(
        &field_program(
            r#"
        var o = Outer.new(Holder.new(Counter.new(4)));
        let seen = select_child(o);
        twice(o.inner.child);
        o.inner.child.value += 1;
        assert(same_identity(o.inner.child, seen));
        return seen.value;
    "#,
        ),
        Ok((9, "9\n")),
    );
}

#[test]
fn factories_keep_one_identity_and_distinguish_owned_calls() {
    verify(
        &field_program(
            r#"
        var c = Counter.new(4);
        let o = nest(c);
        let seen = select_child(o);
        let other = wrap(Counter.new(7));
        let direct = Holder.new(c);
        twice(c);
        assert(same_identity(c, seen));
        assert(direct.child.value == 8);
        assert(other.child.value == 7);
        return seen.value + o.inner.child.value;
    "#,
        ),
        Ok((16, "7\n8\n")),
    );
    verify(
        &field_program(
            r#"
        var c = Counter.new(4);
        let h = wrap(forward(c));
        c.inc();
        return h.child.value;
    "#,
        ),
        Ok((5, "5\n")),
    );
}

#[test]
fn field_stores_allow_mutation_through_either_writable_name() {
    verify(
        &field_program(
            r#"
        var c = Counter.new(4);
        var h = Holder.new(c);
        let seen = inspect(h);
        c.inc();
        h.child.inc();
        assert(same_identity(c,h.child));
        return seen.value + c.value;
    "#,
        ),
        Ok((12, "6\n")),
    );
    verify(
        &field_program(
            r#"
        var c = Counter.new(4);
        var h = Holder.new(Counter.new(2));
        h.child = c;
        twice(c);
        assert(h.child.value == 8);
        return c.value;
    "#,
        ),
        Ok((8, "2\n8\n")),
    );
}

#[test]
fn field_stores_preserve_an_earlier_observer() {
    verify(
        &field_program(
            r#"
        var c = Counter.new(4);
        let seen = forward(c);
        let h = wrap(c);
        assert(same_identity(seen, h.child));
        return seen.value + h.child.value;
    "#,
        ),
        Ok((8, "4\n")),
    );
}

#[test]
fn field_setters_follow_reordered_inputs_and_keep_skipped_owners() {
    for call in ["h.replace(c);", "install(c, h);"] {
        let source = field_program(&format!(
            r#"
            var c = Counter.new(4);
            var h = Holder.new(Counter.new(2));
            {call}
            let seen = inspect(h);
            twice(c);
            assert(same_identity(c, seen));
            return h.child.value + seen.value;
        "#,
        )) + r#"
            fn install(c: Counter, var h: Holder) { save(h, c); }
            fn save(var h: Holder, c: Counter) { h.replace(c); }
        "#;
        verify(&source, Ok((16, "2\n8\n")));
    }
    let conditional = field_program(
        r#"
        var c = Counter.new(4);
        var h = Holder.new(Counter.new(2));
        maybe(h, c, false);
        c.inc();
        return h.child.value;
    "#,
    ) + r#"
        fn maybe(var h: Holder, c: Counter, flag: bool) {
            if flag { h.child = c; }
        }
    "#;
    verify(&conditional, Ok((2, "2\n5\n")));
}

#[test]
fn field_stores_across_modules_preserve_identity_and_expire_old_weak_handles() {
    let model = r#"
        pub class Issue {
            pub value: i32
            new(n: i32) { self.value = n; }
            pub fn edit(var self) { self.value += 1; }
            drop() { println(self.value); }
        }
        pub class Board {
            pub issue: Issue
            new(issue: Issue) { self.issue = issue; }
            pub fn replace(var self, issue: Issue) { self.issue = issue; }
            pub fn current(self): Issue { return self.issue; }
        }
    "#;
    let service = r#"
        use crate.model.{Issue, Board};
        pub fn open_board(issue: Issue): Board { return Board.new(issue); }
        pub fn view(board: Board): Issue { return follow(board.current()); }
        fn follow(issue: Issue): Issue { return issue; }
        pub fn attach(item: Issue, var board: Board) { apply(board, item); }
        fn apply(var board: Board, issue: Issue) { board.replace(issue); }
    "#;
    let main = r#"
        mod model;
        mod service;
        use crate.model.{Issue, Board};
        use crate.service.{open_board, view, attach};
        fn main(): i32 {
            var issue = Issue.new(4);
            let first = open_board(issue);
            let before = view(first);
            issue.edit();
            assert(before.value == 5 && same_identity(issue, before));

            var next = Issue.new(7);
            var board = Board.new(Issue.new(2));
            let old: weak Issue = board.issue;
            assert(old.is_alive());
            attach(next, board);
            assert(!old.is_alive());
            let after = view(board);
            next.edit();
            assert(same_identity(next, after));
            return before.value + after.value;
        }
    "#;
    verify_project(
        main,
        &[("model.cl", model), ("service.cl", service)],
        Ok((13, "2\n8\n5\n")),
    );
}

fn append_setters(source: &mut String, depth: usize) {
    use std::fmt::Write;
    for i in 0..=depth {
        let (parameters, args) = if i % 2 == 0 {
            ("x: Counter, var h: Holder", "h, x")
        } else {
            ("var h: Holder, x: Counter", "x, h")
        };
        let call = if i == depth {
            "h.replace(x)".to_owned()
        } else {
            format!("save_{}({args})", i + 1)
        };
        writeln!(source, "fn save_{i}({parameters}) {{ {call}; }}").unwrap();
    }
}

#[test]
fn field_setters_propagate_beyond_the_contract_pass_limit() {
    let mut source = field_program(
        r#"
        var c = Counter.new(4);
        var h = Holder.new(Counter.new(2));
        save_0(c, h);
        let seen = h.get();
        c.inc();
        assert(same_identity(c, seen));
        return seen.value;
    "#,
    );
    append_setters(&mut source, 96);
    verify(&source, Ok((5, "2\n5\n")));
}

#[test]
fn field_chains_converge_independently_of_declaration_order() {
    use std::fmt::Write;
    let mut source = field_program(
        r#"
        var a = Counter.new(4);
        let holder = build_0(a);
        let first = read_0(holder);
        var h = Holder.new(Counter.new(2));
        var b = Counter.new(7);
        save_0(b, h);
        let second = read_0(h);
        a.inc();
        b.inc();
        assert(same_identity(a, first) && same_identity(b, second));
        return first.value + second.value;
    "#,
    );
    // Callers precede callees. A full type-check per forwarded store used
    // to exhaust the contract pass budget before the layouts converged.
    for i in 0..24 {
        let next = i + 1;
        writeln!(
            source,
            "fn build_{i}(x: Counter): Holder {{ return build_{next}(x); }}
             fn read_{i}(h: Holder): Counter {{ return read_{next}(h); }}"
        )
        .unwrap();
    }
    append_setters(&mut source, 24);
    source.push_str(
        r#"
        fn build_24(x: Counter): Holder { return Holder.new(x); }
        fn read_24(h: Holder): Counter { return h.get(); }
    "#,
    );
    verify(&source, Ok((13, "2\n8\n5\n")));
}

#[test]
fn field_replacement_waits_for_the_last_use_of_the_installed_object() {
    let prefix = r#"
        var c = Counter.new(4);
        var h = Holder.new(Counter.new(2));
        h.replace(c);
        let seen = inspect(h);
    "#;
    verify(
        &field_program(&format!(
            "{prefix} h.replace(Counter.new(3)); return c.value + seen.value;"
        )),
        Err("E0381"),
    );
    verify(
        &field_program(&format!(
            r#"{prefix}
            twice(c);
            let value = seen.value;
            h.replace(Counter.new(3));
            return value + h.child.value;
            "#
        )),
        Ok((11, "2\n8\n3\n")),
    );
}

#[test]
fn field_guards_cover_nested_arguments_and_ambiguous_results() {
    let nested = field_program(
        r#"
        var c = Counter.new(4);
        let outer = nest(c);
        combine(c, outer);
        return select_child(outer).value;
    "#,
    ) + "fn combine(var c: Counter, o: Outer) { c.value += o.inner.child.value; }";
    verify(&nested, Err("E0381"));
    let ambiguous = field_program(
        r#"
        var c = Counter.new(4);
        let h = wrap(c);
        let other = Counter.new(1);
        let seen = choose(h.child, other, true);
        twice(c);
        return seen.value;
    "#,
    ) + r#"
        fn choose(a: Counter, b: Counter, flag: bool): Counter {
            if flag { return a; }
            return b;
        }
    "#;
    verify(&ambiguous, Ok((8, "1\n8\n")));
}

#[test]
fn retained_fields_keep_lifetime_and_call_guards() {
    for statement in ["pair(c, h);", "reverse(h, c);", "write_read(c, h.child);"] {
        verify(
            &field_program(&format!(
                "var c = Counter.new(4); let h = wrap(c); {statement} return h.child.value;"
            )),
            Err("E0381"),
        );
    }
    verify(
        &field_program(
            r#"
        var h = Holder.new(Counter.new(1));
        let seen = inspect(h);
        h.child = Counter.new(2);
        return seen.value;
    "#,
        ),
        Err("E0381"),
    );
    verify(
        &field_program(
            r#"
        let c = Counter.new(4);
        var h = Holder.new(c);
        h.child.inc();
        return c.value;
    "#,
        ),
        Err("E0381"),
    );
    let escape = field_program("return leak().child.value;")
        + r#"
        fn leak(): Holder {
            let c = Counter.new(4);
            let h = wrap(c);
            println(c.value);
            return h;
        }
    "#;
    verify(&escape, Err("E0395"));
}

#[test]
fn nested_fields_observe_updates_and_end_at_the_last_read() {
    verify(
        &field_program(
            r#"
        var c = Counter.new(4);
        let h = wrap(c);
        var i = 0;
        while i < 3 { c.inc(); i += 1; }
        let value = h.child.value;
        c = Counter.new(9);
        return value;
    "#,
        ),
        Ok((7, "7\n9\n")),
    );
    verify(
        &field_program(
            r#"
        var c = Counter.new(4);
        let h = wrap(c);
        c.inc();
        assert(false);
        return h.child.value;
    "#,
        ),
        Ok((101, "5\n")),
    );
    verify(
        &field_program(
            r#"
        var c = Counter.new(4);
        let alias = c;
        var h = Holder.new(alias);
        h.child.value = 9;
        return c.value;
    "#,
        ),
        Err("E0381"),
    );
}

#[test]
fn generic_holder_and_independent_fields_keep_their_owners() {
    let source = field_program(
        r#"
        var item = Counter.new(4);
        let h = box_item(item);
        let other = Holder.new(Counter.new(6));
        pair(item, other);
        return h.item.value;
    "#,
    ) + r#"
        class Boxed<T> {
            pub item: T
            new(item: T) { self.item = item; }
        }
        fn box_item<T>(x: T): Boxed<T> { return Boxed<T>.new(x); }
    "#;
    verify(&source, Ok((10, "6\n10\n")));
}

#[test]
fn conditional_stores_preserve_both_sources_and_drop_only_the_displaced_value() {
    for store in [
        "if flag { h.child = a; } else { h.child = b; }",
        "h.child = if flag { a } else { b };",
        "select_into(h, a, b, flag);",
    ] {
        for (flag, expected) in [(true, 24), (false, 33)] {
            let code = field_program(&format!(
                r#"
                var a = Counter.new(4);
                var h = Holder.new(Counter.new(2));
                var b = Counter.new(7);
                let flag = {flag};
                {store}
                a.inc();
                twice(b);
                assert(same_identity(h.child, a) == flag);
                return a.value + b.value + h.child.value;
            "#
            )) + r#"
                fn select_into(var h: Holder, a: Counter, b: Counter, flag: bool) {
                    if flag { h.child = a; } else { h.child = b; }
                }
            "#;
            verify(&code, Ok((expected, "2\n14\n5\n")));
        }
    }
}

#[test]
fn guarded_setters_compose_and_evaluate_the_guard_exactly_once() {
    for (flag, expected) in [(true, 11), (false, 8)] {
        let code = field_program(&format!(
            r#"
            var a = Counter.new(4);
            var h = Holder.new(Counter.new(2));
            var visits = 0;
            forward_save(a, guard(visits, {flag}), h);
            a.inc();
            assert(visits == 1);
            return h.child.value + a.value + visits;
        "#
        )) + r#"
            fn guard(var n: i32, flag: bool): bool { n += 1; return flag; }
            fn forward_save(a: Counter, flag: bool, var h: Holder) { save(h, a, flag); }
            fn save(var h: Holder, a: Counter, flag: bool) {
                if flag { h.replace(a); }
            }
        "#;
        verify(&code, Ok((expected, "2\n5\n")));
    }
}

#[test]
fn nested_branches_and_early_exits_join_only_continuing_paths() {
    for (store, expected) in [
        ("if flag { if flag { h.child = a; } }", 10),
        ("if flag { h.child = a; } else { return a.value; }", 10),
        ("if flag { h.replace(a); } else { h.child = a; }", 10),
        ("if !flag { if flag { h.child = a; } }", 7),
    ] {
        verify(
            &field_program(&format!(
                r#"
            var a = Counter.new(4);
            var h = Holder.new(Counter.new(2));
            let flag = a.value == 4;
            {store}
            a.inc();
            return h.child.value + a.value;
        "#
            )),
            Ok((expected, "2\n5\n")),
        );
    }
}

#[test]
fn unresolved_stores_never_erase_effects_or_invalidate_a_live_path() {
    for body in [
        "if flag { println(1); h.child = a; return; }",
        "if flag { return; } h.child = a;",
    ] {
        let code = field_program(
            r#"
            var a = Counter.new(4);
            var h = Holder.new(Counter.new(2));
            save(h, a, true);
            a.inc();
            return h.child.value;
        "#,
        ) + &format!("fn save(var h: Holder, a: Counter, flag: bool) {{ {body} }}");
        verify(&code, Err("E0384"));
    }
    verify(
        &field_program(
            r#"
        var a = Counter.new(4);
        var h = Holder.new(Counter.new(2));
        if a.value == 4 { h.child = a; }
        h.child = Counter.new(7);
        return a.value;
    "#,
        ),
        Err("E0381"),
    );
}

#[test]
fn choices_check_every_possible_collision_and_keep_permissions() {
    let prefix = "var a = Counter.new(4); var b = Counter.new(7); let flag = a.value == 4;";
    let choose = "fn choose(a: Counter, b: Counter, flag: bool): Counter { if flag { return a; } return b; }";
    for decision in ["if flag { a } else { b }", "choose(a, b, flag)"] {
        let body = format!("{prefix} let seen = {decision};");
        for update in ["write_read(a, seen);", "write_read(b, seen);"] {
            verify(
                &(field_program(&format!("{body} {update} return seen.value;")) + choose),
                Err("E0381"),
            );
        }
        verify(
            &(field_program(&format!("{body} a.inc(); twice(b); return seen.value;")) + choose),
            Ok((5, "14\n5\n")),
        );
    }
    verify(&field_program(&format!("{prefix} var selected = if flag {{ a }} else {{ b }}; selected.inc(); twice(b); return a.value + b.value;")),
        Ok((19, "14\n5\n")));
    verify(
        &field_program(
            r#"
        var a = Counter.new(4);
        let b = Counter.new(7);
        var seen = if a.value == 4 { a } else { b };
        seen.inc();
        return seen.value;
    "#,
        ),
        Err("E0317"),
    );
}

#[test]
fn rebinding_a_saved_source_keeps_the_old_identity_and_both_cleanups() {
    for target in ["h.child", "seen"] {
        verify(
            &field_program(&format!(
                r#"
            var c = Counter.new(4);
            let h = wrap(c);
            let seen = inspect(h);
            c.inc();
            c = Counter.new(10);
            assert(!same_identity(c, {target}));
            return {target}.value + c.value;
        "#
            )),
            Ok((15, "10\n5\n")),
        );
    }
    for (store, expected, trace) in [
        ("h.replace(c);", 14, "2\n9\n5\n"),
        ("if c.value == 4 { h.child = c; }", 14, "2\n9\n5\n"),
        ("if c.value == 3 { h.child = c; }", 11, "9\n2\n5\n"),
    ] {
        let code = field_program(&format!(
            r#"
            var c = Counter.new(4);
            var h = Holder.new(Counter.new(2));
            {store}
            c.inc();
            c = fresh();
            return h.child.value + c.value;
        "#
        )) + "fn fresh(): Counter { return Counter.new(9); }";
        verify(&code, Ok((expected, trace)));
    }
    verify(
        &field_program(
            r#"
        var c = Counter.new(4);
        var alias = c;
        alias.inc();
        alias = Counter.new(9);
        alias.inc();
        return c.value + alias.value;
    "#,
        ),
        Ok((15, "10\n5\n")),
    );
}

fn async_field_program(body: &str) -> String {
    field_program(body).replace("fn main(): i32", "fn main(): async i32")
        + r#"
        fn pause(): async { yield_now(); }
        fn change(var c: Counter): async { pause(); c.inc(); yield_now(); }
        fn touch(var c: Counter): async { change(c); }
        fn late(c: Counter): async Counter { pause(); return c; }
        fn later(c: Counter): async Counter { yield_now(); return late(c); }
        fn later_wrap(c: Counter): async Holder { pause(); return wrap(c); }
        fn later_read(h: Holder): async Counter { pause(); return inspect(h); }
        fn later_set(var h: Holder, c: Counter): async { pause(); h.child = c; }
    "#
}

#[test]
fn nested_rebinding_keeps_owners_alive_only_on_initialized_paths() {
    for (body, exit, drops) in [
        ("if flag { if flag { a=Counter.new(9); } else { a=Counter.new(1); } } a.inc();", 14, "10\n4\n"),
        ("if !flag { a=Counter.new(9); } a.inc();", 10, "5\n"),
        ("if flag { var b=Counter.new(9); if flag { a=b; } b.inc(); } a.inc();", 15, "11\n4\n"),
        ("if flag { var b=Counter.new(9); var link=b; a=link; b.inc(); } a.inc();",15,"11\n4\n"),
        ("if flag { var a=Counter.new(1); if flag { a=Counter.new(2); } a.inc(); } a.inc();",10,"1\n3\n5\n"),
        ("if flag { a=Counter.new(7); let seen=forward(a); if flag { a=Counter.new(10); } assert(seen.value==7); }",14,"10\n7\n4\n"),
        ("var i=0; while i<3 { a=Counter.new(a.value+1); i+=1; }",11,"5\n6\n7\n4\n"),
        ("var i=0; while i<3 { if i!=1 { a=Counter.new(a.value+1); } i+=1; }",10,"5\n6\n4\n"),
        ("var i=0; while i>3 { a=Counter.new(9); i+=1; } a.inc();",10,"5\n"),
        ("if flag { a=Counter.new(9); return a.value+h.child.value; }",13,"9\n4\n"),
    ] {
        let code=field_program(&format!("var a=Counter.new(4); let flag=a.value==4; let h=wrap(a); {body} return a.value+h.child.value;"));
        verify(&code,Ok((exit,drops)));
    }
    let code = field_program(
        "var a=Counter.new(4);let h=wrap(a);if a.value==4 {a=bad();}return h.child.value+a.value;",
    ) + "fn bad():Counter {assert(false);return Counter.new(9);}";
    verify(&code, Ok((101, "4\n")));
}

#[test]
fn nested_rebinding_preserves_permissions_and_checks_the_back_edge() {
    let code = field_program("var a=Counter.new(4);replace(a);return a.value;")
        + "fn replace(var c:Counter){if c.value==4 {c=Counter.new(9);}}";
    verify(&code, Err("E0382"));
    verify(&field_program("var a=Counter.new(4);let h=wrap(a);if a.value==4 {let b=Counter.new(1);a=b;}a.inc();return h.child.value;"),Err("E0317"));
    verify(
        &field_program(
            r#"
        var a=Counter.new(4);
        let h=wrap(a);
        var i=0;
        while i<3 {
            let seen=forward(a);
            a=Counter.new(a.value+1);
            println(seen.value);
            i+=1;
        }
        return h.child.value+a.value;
    "#,
        ),
        Err("E0381"),
    );
}

#[test]
fn setter_effects_keep_their_order_across_the_field_cleanup() {
    for (condition, exit, trace) in [
        ("true", 10, "42\n10\n11\n2\n12\n14\n5\n"),
        ("false", 7, "42\n10\n13\n14\n2\n5\n"),
    ] {
        let code = field_program(
            r#"
            var a=Counter.new(4);
            var h=Holder.new(Counter.new(2));
            save(h,a,decide());
            a.inc();
            return a.value+h.child.value;
        "#,
        ) + r#"
            fn save(var h:Holder,c:Counter,flag:bool) {
                println(10);
                if flag { println(11); h.child=c; println(12); }
                else { println(13); }
                println(14);
            }
        "# + &format!("fn decide():bool {{println(42);return {condition};}}");
        verify(&code, Ok((exit, trace)));
    }
    let code=field_program("var a=Counter.new(4); var h=Holder.new(Counter.new(2)); fail(h,a,true); a.inc(); return h.child.value;")
        +"fn fail(var h:Holder,c:Counter,flag:bool){if flag {println(11);h.child=c;assert(false);}}";
    verify(&code, Ok((101, "11\n2\n4\n")));
}

#[test]
fn setter_effects_follow_reordered_arguments_and_scalar_calls() {
    for (flag, exit) in [("true", 33), ("false", 32)] {
        let code = field_program(&format!(
            r#"
            var a=Counter.new(4);
            var h=Holder.new(Counter.new(2));
            var n=0;
            record(n,h,{flag},a);
            a.inc();
            return n+h.child.value+a.value;
        "#
        )) + r#"
            fn record(var n:i32,var h:Holder,flag:bool,c:Counter){count(h,c,flag,n);}
            fn bump(var n:i32){n+=1;}
            fn count(var h:Holder,c:Counter,flag:bool,var n:i32){
                bump(n);
                if flag {n+=2;h.replace(c);n+=4;} else {n+=8;}
                n+=16;
            }
        "#;
        verify(&code, Ok((exit, "2\n5\n")));
    }
    let code=field_program(r#"
        var a=Counter.new(4);
        var b=Counter.new(7);
        var h=Holder.new(Counter.new(2));
        choose(h,a,false,b);
        a.inc();
        b.inc();
        return h.child.value+a.value+b.value;
    "#)+"fn choose(var h:Holder,c:Counter,flag:bool,b:Counter){if flag {println(11);h.child=c;}else{println(12);h.child=b;println(13);}}";
    verify(&code, Ok((21, "12\n2\n13\n8\n5\n")));
}

#[test]
fn conditional_setter_updates_the_receivers_own_fields() {
    for (flag, expected) in [("true", 33), ("false", 32)] {
        let code = field_program(&format!(
            r#"
            var a = Counter.new(4);
            var log = Journal.new(Counter.new(2));
            record(log, a, {flag});
            a.inc();
            return log.count + log.child.value + a.value;
        "#,
        )) + r#"
            class Journal {
                pub child: Counter
                pub count: i32
                new(c: Counter) { self.child = c; self.count = 0; }
            }
            fn record(var log: Journal, c: Counter, flag: bool) {
                log.count += 1;
                if flag {
                    log.count += 2;
                    log.child = c;
                    log.count += 4;
                } else {
                    log.count += 8;
                }
                log.count += 16;
            }
        "#;
        verify(&code, Ok((expected, "2\n5\n")));
    }
}

#[test]
fn linked_objects_cross_a_task_boundary_until_join_or_cancel() {
    for (body,exit,drops) in [
        ("let h=wrap(a);let t=spawn(read_child(h));let n=t.join();a.inc();return n+a.value+h.child.value;",14,"5\n"),
        ("let h=wrap(a);let t=spawn(read_child(h));t.cancel();a.inc();return a.value;",5,"5\n"),
        ("let h=nest(a);let t=spawn(together(h,a));let v=t.join();a.inc();return v+h.inner.child.value;",9,"5\n"),
        ("let h=wrap(a);let t=spawn(increment(a));let v=t.join();return v+h.child.value;",10,"5\n"),
        ("let h=wrap(a);if a.value==4 {a=Counter.new(9);}let t=spawn(read_child(h));let v=t.join();a.inc();return v+a.value;",14,"10\n4\n"),
        ("var h=Holder.new(Counter.new(2));if a.value==4 {h.child=a;}let t=spawn(read_child(h));let n=t.join();a.inc();return n+h.child.value;",9,"2\n5\n"),
        ("let h=wrap(a);let t=spawn(delegate(h));let v=t.join();a.inc();return v+a.value;",9,"5\n"),
    ] {
        let code=async_field_program(&format!("var a=Counter.new(4); {body}"))+r#"
            fn read_child(h:Holder):async i32 { pause();return h.child.value; }
            fn increment(var c:Counter):async i32 { touch(c);return c.value; }
            fn together(h:Outer,c:Counter):async i32 { pause();assert(same_identity(h.inner.child,c));return c.value; }
            fn delegate(h:Holder):async i32 { let child=spawn(read_child(h));return child.join(); }
        "#;
        verify(&code,Ok((exit,drops)));
    }
}

#[test]
fn linked_task_waits_for_cleanup_on_failure_and_parent_cancellation() {
    let code=async_field_program("var a=Counter.new(4);let h=wrap(a);let t=spawn(broken(h));let n=t.join();a.inc();return n+a.value;")
        +"fn broken(h:Holder):async i32 {yield_now();assert(h.child.value==9);return 1;}";
    verify(&code, Ok((101, "4\n")));
    let code = async_field_program("let t=spawn(parent());yield_now();t.cancel();return 0;")
        + r#"
        fn sub(h:Holder):async i32 {let token=Counter.new(3);yield_now();return h.child.value;}
        fn parent():async i32 {
            var a=Counter.new(8);
            let h=wrap(a);
            let child=spawn(sub(h));
            let n=child.join();
            a.inc();
            return n+a.value;
        }
    "#;
    verify(&code, Ok((0, "3\n8\n")));
}

#[test]
fn linked_tasks_reject_escaped_handles_and_unproven_intervening_work() {
    for body in [
        "let t=spawn(read_child(h));return 1;",
        "let t=spawn(read_child(h));yield_now();a.inc();return t.join()+a.value;",
        "let t=spawn(read_child(h));let u=spawn(read_child(h));return u.join();",
        "let t=spawn(both(h,a));return t.join();",
    ] {
        let code = async_field_program(&format!(
            "var a=Counter.new(4);let h=wrap(a);a.inc();{body}"
        )) + r#"
            fn read_child(h:Holder):async i32 {pause();return h.child.value;}
            fn both(h:Holder,var c:Counter):async i32 {pause();c.inc();return h.child.value;}
        "#;
        verify(&code, Err("E0950"));
    }
}

#[test]
fn parent_work_happens_before_the_wait() {
    let source = async_field_program(
        r#"
        var a = Counter.new(4);
        let h = wrap(a);
        let task = spawn(read_child(h));
        println(20);
        let x = task.join();
        a.inc();
        return x + a.value;
    "#,
    ) + r#"
        fn read_child(h: Holder): async i32 {
            println(10);
            yield_now();
            yield_now();
            println(30);
            return h.child.value;
        }
    "#;
    verify(&source, Ok((9, "10\n20\n30\n5\n")));
}

#[test]
fn parent_can_mutate_an_independent_graph_and_suspend() {
    let source = async_field_program(
        r#"
        var a = Counter.new(4);
        var b = Counter.new(7);
        let first = nest(a);
        let second = wrap(b);
        let task = spawn(read_child(first));
        var i = 0;
        while i < 3 {
            if i == 2 { b.inc(); } else { yield_now(); }
            i += 1;
        }
        touch(b);
        let before = second.child.value;
        let result = task.join();
        a.inc();
        return before + result + first.inner.child.value;
    "#,
    ) + "fn read_child(o: Outer): async i32 { pause(); return o.inner.child.value; }";
    verify(&source, Ok((18, "9\n5\n")));
}

#[test]
fn parent_can_share_reads_and_use_a_synchronous_job_as_a_direct_call() {
    let source = async_field_program(
        r#"
        var a = Counter.new(4);
        let h = wrap(a);
        let task = spawn(read_child(h));
        let by_name = relay(a);
        let before = read_child(h) + by_name.value;
        yield_now();
        let result = task.join();
        a.inc();
        return before + result + h.child.value;
    "#,
    ) + "fn read_child(h: Holder): i32 { return h.child.value; }";
    verify(&source, Ok((17, "5\n")));
}

#[test]
fn exclusive_child_allows_separate_parent_writes() {
    let source = async_field_program(
        r#"
        var a = Counter.new(4);
        let h = wrap(a);
        var other = Counter.new(7);
        let task = spawn(increment(a));
        touch(other);
        let result = task.join();
        return result + h.child.value + other.value;
    "#,
    ) + "fn increment(var c: Counter): async i32 { touch(c); return c.value; }";
    verify(&source, Ok((18, "8\n5\n")));
}

#[test]
fn forwarded_graphs_and_alternative_waits_preserve_identity() {
    for (flag, expected) in [("true", 16), ("false", 5)] {
        let source = async_field_program(&format!(
            r#"
            var a = Counter.new(4);
            let h = wrap(a);
            let task = spawn(delegate(h));
            if {flag} {{
                pause();
                let result = task.join();
                a.inc();
                return result + a.value;
            }} else {{
                task.cancel();
                a.inc();
                return h.child.value;
            }}
        "#,
        )) + r#"
            fn read_child(h: Holder): async i32 { pause(); return h.child.value; }
            fn independent(x: i32): async i32 { pause(); return x + 3; }
            fn delegate(h: Holder): async i32 {
                let child = spawn(read_child(h));
                let n = independent(4);
                return child.join() + n;
            }
        "#;
        verify(&source, Ok((expected, "5\n")));
    }
}

#[test]
fn parent_failure_drains_sleeping_child_before_releasing_owners() {
    for work in [
        "assert(false);",
        "pause(); fail();",
        "let x = fail_later();",
    ] {
        let source = async_field_program(&format!(
            r#"
            var a = Counter.new(4);
            let h = wrap(a);
            let task = spawn(read_child(h));
            {work}
            return task.join() + a.value;
        "#,
        )) + r#"
            fn read_child(h: Holder): async i32 {
                let token = Counter.new(3);
                sleep_millis(100);
                return h.child.value;
            }
            fn fail() { assert(false); }
            fn fail_later(): async i32 { pause(); fail(); return 1; }
        "#;
        verify(&source, Ok((101, "3\n4\n")));
    }
}

#[test]
fn cancellation_during_parent_work_drains_the_exact_child() {
    let source = async_field_program(
        r#"
        let task = spawn(parent());
        yield_now();
        yield_now();
        yield_now();
        task.cancel();
        return 0;
    "#,
    ) + r#"
        fn sub(h: Holder): async i32 {
            let token = Counter.new(3);
            sleep_millis(500);
            return h.child.value;
        }
        fn parent(): async i32 {
            var a = Counter.new(8);
            let h = wrap(a);
            let child = spawn(sub(h));
            println(7);
            sleep_millis(500);
            println(9);
            return child.join() + a.value;
        }
    "#;
    verify(&source, Ok((0, "7\n3\n8\n")));
}

#[test]
fn repeated_parent_work_releases_one_owner_per_iteration() {
    let source = async_field_program(
        r#"
        var i = 0;
        while i < 1024 {
            var a = Counter.new(4);
            let h = wrap(a);
            let task = spawn(read_child(h));
            var b = Counter.new(6);
            b.inc();
            yield_now();
            if i % 2 == 0 { assert(task.join() == 4); } else { task.cancel(); }
            a.inc();
            assert(h.child.value + b.value == 12);
            i += 1;
        }
        return 0;
    "#,
    ) + "fn read_child(h: Holder): async i32 { pause(); return h.child.value; }";
    verify(&source, Ok((0, &"7\n5\n".repeat(1024))));
}

#[test]
fn pending_child_protects_aliases_on_every_parent_path() {
    for body in [
        "let t=spawn(read_child(h)); yield_now(); a.inc(); return t.join();",
        "let t=spawn(read_child(h)); if a.value==5 { a.value=7; } return t.join();",
        "var c=a; let t=spawn(read_child(h)); c.inc(); return t.join();",
        "let t=spawn(read_child(h)); var i=0; while i<3 {if i==2 {a.inc();} i+=1;} return t.join();",
        "let t=spawn(increment(a)); let x=h.inner.child.value; return x+t.join();",
        "let c=relay(a); let t=spawn(increment(a)); println(c.value); return t.join();",
        "var b=Counter.new(7); let c=if a.value==4 {a}else{b}; let t=spawn(increment(a)); println(c.value); return t.join()+a.value;",
        "let t=spawn(read_child(h)); if a.value==0 {return 1;} return t.join();",
        "let u=spawn(pause()); let t=spawn(read_child(h)); u.join(); a.inc(); return t.join()+a.value;",
    ] {
        let source = async_field_program(&format!(
            "var a=Counter.new(4); let h=nest(a); {body}"
        )) + r#"
            fn read_child(o: Outer): async i32 { pause(); return o.inner.child.value; }
            fn increment(var c: Counter): async i32 { touch(c); return c.value; }
        "#;
        verify(&source, Err("E0950"));
    }
}

fn sibling_program(body: &str) -> String {
    let api = r#"
        class Counter {
            pub value: i32
            new(value: i32) { self.value = value; }
            pub fn inc(var self) { self.value += 1; }
        }
        class Pair {
            pub left: Counter
            pub right: Counter
            new(a: Counter, b: Counter) { self.left = a; self.right = b; }
        }
        class Numbers {
            pub x: i32
            pub y: i32
            new() { self.x = 4; self.y = 5; }
        }
        fn wrap(a: Counter, b: Counter): Pair { return Pair.new(a, b); }
        fn relay(a: Counter): Counter { return a; }
        fn read(c: Counter): async i32 { yield_now(); return c.value; }
        fn inc(var c: Counter): async i32 { yield_now(); c.inc(); return c.value; }
        fn left(var p: Pair): async i32 { yield_now(); p.left.inc(); return p.left.value; }
        fn right(var p: Pair): async i32 { yield_now(); p.right.inc(); return p.right.value; }
        fn x_axis(var p: Numbers): async i32 { yield_now(); p.x += 1; return p.x; }
        fn y_axis(var p: Numbers): async i32 { yield_now(); p.y += 1; return p.y; }
        fn pause(): async { yield_now(); }
    "#;
    format!("{api}\nfn main(): async i32 {{\n{body}\n}}")
}

#[test]
fn sibling_readers_can_share_the_last_use_across_scopes() {
    for (body, result) in [
        ("let x = spawn(read(a)); let y = spawn(read(a)); return y.join() + x.join();", 8),
        ("let x = spawn(read(a)); if a.value == 4 { let y = spawn(read(a)); y.join(); } return x.join();", 4),
        ("let x = spawn(read(a)); let y = spawn(read(a)); y.cancel(); let n = x.join(); a.inc(); return n + a.value;", 9),
        ("let u = spawn(pause()); let t = spawn(read(a)); u.join(); return t.join() + a.value;", 8),
        ("let x = spawn(read(a)); let u = spawn(pause()); u.join(); return x.join() + a.value;", 8),
    ] {
        let source = sibling_program(&format!("var a = Counter.new(4); {body}"));
        verify(&source, Ok((result, "")));
    }
    let source = async_field_program(
        "var a=Counter.new(4);let h=wrap(a);a.inc();let t=spawn(read_child(h));let u=spawn(read_child(h));return u.join()+t.join();",
    ) + "fn read_child(h: Holder): async i32 { pause(); return h.child.value; }";
    verify(&source, Ok((10, "5\n")));
}

#[test]
fn sibling_writers_release_only_the_waited_object() {
    for (body, result) in [
        ("let x=spawn(inc(a)); let y=spawn(inc(b)); x.join(); a.inc(); yield_now(); y.join(); return a.value+b.value;", 12),
        ("let x=spawn(inc(a)); let y=spawn(inc(b)); let v=y.join(); if v==6 { b.inc(); } return x.join()+a.value+b.value;", 17),
        ("let x=spawn(inc(a)); if b.value==5 { let y=spawn(inc(b)); y.join(); } return x.join()+a.value+b.value;", 16),
        ("let flag=a.value==4; let x=spawn(inc(a)); let y=spawn(inc(b)); let v=if flag {x.join()+y.join()} else {y.join()+x.join()}; return v+a.value+b.value;", 22),
        ("let h=wrap(a,b); let x=spawn(inc(a)); let y=spawn(read(h.right)); return x.join()+y.join()+a.value;", 15),
    ] {
        let source = sibling_program(&format!("var a=Counter.new(4); var b=Counter.new(5); {body}"));
        verify(&source, Ok((result, "")));
    }
}

#[test]
fn sibling_writes_to_separate_fields_preserve_the_same_object() {
    for (first, second) in [
        ("inc(p.left)", "inc(p.right)"),
        ("left(p)", "right(p)"),
        ("left(p)", "inc(p.right)"),
    ] {
        let source = sibling_program(&format!(
            r#"
            var p = Pair.new(Counter.new(4), Counter.new(5));
            let x = spawn({first});
            let y = spawn({second});
            let a = x.join();
            p.left.inc();
            let b = y.join();
            return a + b + p.left.value + p.right.value;
        "#
        ));
        verify(&source, Ok((23, "")));
    }
    let source = sibling_program(
        r#"
        var p = Numbers.new();
        let x = spawn(x_axis(p));
        p.y += 1;
        let y = spawn(y_axis(p));
        let v = y.join() + x.join();
        return v + p.x + p.y;
    "#,
    );
    verify(&source, Ok((24, "")));
}

#[test]
fn sibling_conflicts_include_all_origins_and_all_normal_exits() {
    for body in [
        "let x=spawn(inc(a)); let y=spawn(inc(a)); return x.join()+y.join()+a.value;",
        "let x=spawn(read(a)); let y=spawn(inc(a)); return x.join()+y.join();",
        "let c=relay(a); let x=spawn(inc(a)); let y=spawn(read(c)); return x.join()+y.join()+a.value;",
        "let c=if a.value==4 {a}else{b}; let x=spawn(inc(b)); let y=spawn(read(c)); return x.join()+y.join()+a.value+b.value;",
        "var h=wrap(a,a); let x=spawn(inc(h.left)); let y=spawn(read(h.right)); return x.join()+y.join()+a.value;",
        "var h=wrap(a,b); let x=spawn(inc(a)); let y=spawn(read(h.left)); return x.join()+y.join()+a.value;",
        "var p=Pair.new(Counter.new(1), Counter.new(2)); let x=spawn(left(p)); let y=spawn(inc(p.left)); return x.join()+y.join()+p.right.value;",
        "let x=spawn(inc(a)); let y=spawn(inc(b)); x.join(); b.inc(); y.join(); return a.value+b.value;",
        "let x=spawn(read(a)); let y=spawn(read(a)); x.cancel(); a.inc(); return y.join()+a.value;",
        "let x=spawn(read(a)); let y=spawn(read(a)); let z=spawn(read(a)); x.join(); z.cancel(); a.inc(); return y.join();",
        "let flag=a.value==0; let x=spawn(inc(a)); let y=spawn(inc(b)); if flag {x.join(); return a.value;} let v=y.join()+x.join(); return v+a.value+b.value;",
        "let x=spawn(inc(a)); let y=spawn(inc(b)); x.join(); return a.value+b.value;",
    ] {
        let source = sibling_program(&format!("var a=Counter.new(4); var b=Counter.new(5); {body}"));
        verify(&source, Err("E0950"));
    }
}

#[test]
fn sibling_cleanup_drains_all_live_handles_before_the_shared_owner() {
    for (body, exit, drops) in [
        ("let a=Counter.new(4); let x=spawn(slow(a)); let y=spawn(slow(a)); assert(false); return x.join()+y.join()+a.value;", 101, "3\n3\n4\n"),
        ("let a=Counter.new(4); let x=spawn(slow(a)); let y=spawn(bad(a)); return y.join()+x.join()+a.value;", 101, "3\n4\n"),
        ("let a=Counter.new(4); let x=spawn(slow(a)); let y=spawn(done(a)); y.join(); assert(false); return x.join()+a.value;", 101, "3\n4\n"),
        ("let t=spawn(parent()); yield_now(); yield_now(); yield_now(); yield_now(); yield_now(); t.cancel(); return 0;", 0, "7\n3\n3\n4\n"),
    ] {
        let source = async_field_program(body) + r#"
            fn slow(c: Counter): async i32 {
                let token = Counter.new(3);
                sleep_millis(500);
                return c.value;
            }
            fn bad(c: Counter): async i32 { pause(); assert(false); return c.value; }
            fn done(c: Counter): async i32 { pause(); return c.value; }
            fn parent(): async i32 {
                let a = Counter.new(4);
                let x = spawn(slow(a));
                let y = spawn(slow(a));
                println(7);
                sleep_millis(500);
                println(9);
                return x.join() + y.join() + a.value;
            }
        "#;
        verify(&source, Ok((exit, drops)));
    }
}

#[test]
fn sibling_slots_are_reusable_after_join_and_cancellation() {
    let source = sibling_program(
        r#"
        var i = 0;
        while i < 1024 {
            var a = Counter.new(4);
            var b = Counter.new(5);
            let x = spawn(inc(a));
            let y = spawn(inc(b));
            if i % 2 == 0 { x.cancel(); } else { x.join(); }
            let r = y.join();
            assert(r == 6);
            assert(b.value == 6);
            assert(a.value == 4 || a.value == 5);
            i += 1;
        }
        return 0;
    "#,
    );
    verify(&source, Ok((0, "")));
}

#[test]
fn direct_async_calls_return_the_original_object_or_a_holder_after_suspension() {
    for (body, expected, trace) in [
        ("let seen = later(c); touch(c); return seen.value;", 5, "5\n"),
        ("let h = later_wrap(c); let seen = later_read(h); touch(c); return seen.value + h.child.value;", 10, "5\n"),
        ("var h = Holder.new(Counter.new(2)); later_set(h, c); touch(c); return h.child.value;", 5, "2\n5\n"),
        ("let h = wrap(c); let seen = inspect(h); touch(c); c = Counter.new(9); pause(); return seen.value + c.value;", 14, "9\n5\n"),
        ("var h = Holder.new(Counter.new(2)); if c.value == 4 { h.child = c; } let seen = inspect(h); pause(); touch(c); c = Counter.new(9); pause(); return seen.value + c.value;", 14, "2\n9\n5\n"),
    ] {
        verify(&async_field_program(&format!("var c = Counter.new(4); {body}")), Ok((expected, trace)));
    }
}

#[test]
fn suspended_calls_check_each_origin_and_preserve_the_callers_mutable_parameter() {
    for (flag, expected) in [(true, 5), (false, 14)] {
        let code = async_field_program(&format!(
            r#"
            var a = Counter.new(4);
            var b = Counter.new(7);
            let seen = select_later(a, b, {flag});
            touch(a);
            yield_now();
            twice(b);
            return seen.value;
        "#
        )) + r#"
            fn select_later(a: Counter, b: Counter, flag: bool): async Counter {
                pause();
                if flag { return a; }
                return b;
            }
        "#;
        verify(&code, Ok((expected, "14\n5\n")));
    }
    let code = async_field_program("var c = Counter.new(4); return tick(c);")
        + r#"
        fn tick(var c: Counter): async i32 {
            let seen = forward(c);
            pause();
            touch(c);
            return seen.value;
        }
    "#;
    verify(&code, Ok((5, "5\n")));
}

#[test]
fn async_unwind_releases_the_single_owner_and_task_boundaries_still_hold() {
    let code = async_field_program(
        r#"
        var c = Counter.new(4);
        let h = wrap(c);
        let seen = inspect(h);
        fail_after_update(c);
        return seen.value;
    "#,
    ) + "fn fail_after_update(var c: Counter): async { touch(c); assert(false); }";
    verify(&code, Ok((101, "5\n")));
    let spawned = async_field_program(
        r#"
        var c = Counter.new(4);
        let h = wrap(c);
        let task = spawn(read_child(h));
        c.inc();
        return task.join();
    "#,
    ) + "fn read_child(h: Holder): async i32 { pause(); return h.child.value; }";
    verify(&spawned, Err("E0950"));
    let escaped = async_field_program("let seen = leak(); return seen.value;")
        + r#"
        fn leak(): async Counter {
            var c = Counter.new(3);
            let seen = forward(c);
            pause();
            return seen;
        }
    "#;
    verify(&escaped, Err("E0395"));
    verify(
        &async_field_program(
            r#"
        var h = Holder.new(Counter.new(2));
        let seen = later_read(h);
        pause();
        h.replace(Counter.new(9));
        return seen.value;
    "#,
        ),
        Err("E0381"),
    );
}

#[test]
fn rebinding_both_candidates_keeps_the_chosen_object_live() {
    for choice in ["if flag { a } else { b }", "pick(a, b, flag)"] {
        for (flag, expected) in [(true, 26), (false, 29)] {
            let code = field_program(&format!(
                r#"
                var a = Counter.new(4);
                var b = Counter.new(7);
                let flag = {flag};
                let selected = {choice};
                a = Counter.new(10);
                b = Counter.new(12);
                return selected.value + a.value + b.value;
            "#
            )) + r#"
                fn pick(a: Counter, b: Counter, flag: bool): Counter {
                    if flag { return a; }
                    return b;
                }
            "#;
            verify(&code, Ok((expected, "12\n10\n7\n4\n")));
        }
    }
}

#[test]
fn guarded_fields_and_rebinding_survive_repeated_frame_cleanup() {
    let code = async_field_program(
        r#"
        var count = 0;
        var result = 0;
        while count < 1024 {
            result += step(count % 2 == 0);
            count += 1;
        }
        assert(result == 32256);
        return 0;
    "#,
    ) + r#"
        fn step(flag: bool): async i32 {
            var a = Counter.new(4);
            var h = Holder.new(Counter.new(2));
            var b = Counter.new(7);
            h.child = if flag { a } else { b };
            let selected = later_read(h);
            touch(a);
            twice(b);
            assert(same_identity(h.child, a) == flag);
            a = Counter.new(10);
            b = Counter.new(12);
            yield_now();
            let expected = if flag { 5 } else { 14 };
            assert(selected.value == expected);
            assert(h.child.value == expected);
            return selected.value + a.value + b.value;
        }
    "#;
    // The displaced value, both new owners, and both original objects.
    let trace = "2\n12\n10\n14\n5\n".repeat(1024);
    verify(&code, Ok((0, &trace)));
}

#[test]
fn direct_async_results_survive_a_deep_chain_of_child_frames() {
    let mut code = async_field_program(
        r#"
        var c = Counter.new(4);
        let seen = link_0(c);
        touch(c);
        return seen.value;
    "#,
    );
    for i in 0..48 {
        code += &format!(
            "fn link_{i}(c: Counter): async Counter {{ yield_now(); return link_{}(c); }}\n",
            i + 1
        );
    }
    code += "fn link_48(c: Counter): async Counter { yield_now(); return c; }";
    verify(&code, Ok((5, "5\n")));
}

#[test]
fn a_failed_factory_does_not_commit_a_rebinding() {
    for (setup, trace) in [
        (
            "var h = Holder.new(Counter.new(2)); h.replace(c);",
            "2\n5\n",
        ),
        ("let h = wrap(c);", "5\n"),
    ] {
        let code = field_program(&format!(
            r#"
            var c = Counter.new(4);
            {setup}
            c.inc();
            c = fail();
            return h.child.value + c.value;
        "#
        )) + "fn fail(): Counter { assert(false); return Counter.new(9); }";
        verify(&code, Ok((101, trace)));
    }
}

#[test]
fn weak_handles_follow_the_object_across_a_conditional_store_and_rebinding() {
    verify(
        &field_program(
            r#"
        var a = Counter.new(4);
        var h = Holder.new(Counter.new(2));
        let before: weak Counter = h.child;
        let original: weak Counter = a;
        if a.value == 4 { h.child = a; }
        a.inc();
        a = Counter.new(8);
        assert(!before.is_alive() && original.is_alive());
        assert(h.child.value == 5);
        h.child = Counter.new(9);
        assert(!original.is_alive());
        return a.value + h.child.value;
    "#,
        ),
        Ok((17, "2\n5\n8\n9\n")),
    );
}

#[test]
fn cancelling_a_pending_class_result_drains_the_callers_owned_storage() {
    let code = async_field_program(
        r#"
        let task = spawn(worker());
        yield_now();
        task.cancel();
        println(3);
        return 7;
    "#,
    ) + r#"
        fn wait_for_item(c: Counter): async Counter {
            sleep_millis(30000);
            return c;
        }
        fn worker(): async i32 {
            var c = Counter.new(4);
            let h = wrap(c);
            c.inc();
            let seen = wait_for_item(h.child);
            return seen.value;
        }
    "#;
    verify(&code, Ok((7, "5\n3\n")));
    let unsupported = async_field_program(
        r#"
        var c = Counter.new(4);
        let h = Checked.new(c);
        yield_now();
        c.inc();
        return h.value.value;
    "#,
    ) + r#"
        class Checked {
            pub value: Counter
            new(c: Counter) { self.value = c; }
            drop() { println(self.value.value); }
        }
    "#;
    verify(&unsupported, Err("E0950"));
}

#[test]
fn promotion_in_the_current_scope_allows_rebinding_after_a_store() {
    verify(
        &field_program(
            r#"
            let c = Counter.new(4);
            var c;
            var h = Holder.new(Counter.new(2));
            if c.value == 4 { h.child = c; }
            c.inc();
            c = Counter.new(9);
            return h.child.value + c.value;
        "#,
        ),
        Ok((14, "2\n9\n5\n")),
    );
    verify(
        &field_program(
            r#"
            let c = Counter.new(4);
            let seen = forward(c);
            var c;
            c.inc();
            c = Counter.new(9);
            return seen.value + c.value;
        "#,
        ),
        Ok((14, "9\n5\n")),
    );
}

#[test]
fn nested_rebinding_setter_and_child_cleanup_agree_across_iterations() {
    let source = async_field_program(
        r#"
        var i=0;
        while i<1024 {
            step(i%2==0);
            i+=1;
        }
        return 0;
    "#,
    ) + r#"
        fn count(var h: Holder, c: Counter, flag: bool, var n: i32) {
            n+=1;
            if flag { n+=2; h.child=c; n+=4; } else { n+=8; }
            n+=16;
        }
        fn consume(h: Holder): async i32 { yield_now(); return h.child.value; }
        fn pass(h: Holder): async i32 {
            let sub=spawn(consume(h));
            return sub.join();
        }
        fn step(flag: bool): async {
            var a=Counter.new(4);
            var h=Holder.new(Counter.new(2));
            var n=0;
            count(h,a,flag,n);
            let task=spawn(pass(h));
            let result=task.join();
            a.inc();
            if flag { assert(result==4 && n==23 && h.child.value==5); }
            else { assert(result==2 && n==25 && h.child.value==2); }
            let old=relay(a);
            if flag {
                var b=Counter.new(7);
                if flag { a=b; }
                b.inc();
            }
            a.inc();
            if flag { assert(old.value==5 && a.value==9); }
            else { assert(old.value==6); }
        }
    "#;
    verify(&source, Ok((0, &"2\n9\n5\n2\n6\n".repeat(512))));
}

#[test]
fn last_use_in_a_loop_can_still_transfer_the_iteration_local() {
    verify(
        &field_program(
            r#"
            var a = Counter.new(4);
            let flag = a.value == 4;
            var i = 0;
            while i < 3 {
                let next = Counter.new(5 + i);
                if flag { a = next; }
                i += 1;
            }
            return a.value;
        "#,
        ),
        Ok((7, "4\n5\n6\n7\n")),
    );
}

#[test]
fn independent_child_can_own_a_forwarded_input_while_the_parent_runs() {
    let source = async_field_program(
        r#"
        var a = Counter.new(4);
        let h = wrap(a);
        let t = spawn(producer(h));
        return t.join();
    "#,
    ) + r#"
        fn read_child(h: Holder): async i32 { yield_now(); return h.child.value; }
        fn producer(h: Holder): async i32 {
            let child = spawn(read_child(h));
            yield_now();
            return child.join();
        }
    "#;
    verify(&source, Ok((4, "4\n")));
}

#[test]
fn an_unrelated_sibling_preserves_the_forwarded_owners_cleanup_order() {
    for (ty, input, value) in [
        ("Counter", "a", "c.value"),
        ("Holder", "wrap(a)", "c.child.value"),
    ] {
        for waits in [
            "let r = child.join(); println(7); return r + other.join();",
            "let n = other.join(); let r = child.join(); println(7); return r + n;",
        ] {
            let source =
                async_field_program(&format!("var a = Counter.new(4); return parent({input});"))
                    + &format!(
                        r#"
                fn read_input(c: {ty}): async i32 {{ yield_now(); return {value}; }}
                fn independent(): async i32 {{ yield_now(); return 5; }}
                fn parent(c: {ty}): async i32 {{
                    let child = spawn(read_input(c));
                    let other = spawn(independent());
                    {waits}
                }}
            "#
                    );
            verify(&source, Ok((9, "4\n7\n")));
        }
    }
}

#[test]
fn a_forwarded_input_stays_live_for_both_sibling_readers() {
    for waits in ["x.join() + y.join()", "y.join() + x.join()"] {
        let source = async_field_program("let a = Counter.new(4); return parent(a);")
            + &format!(
                r#"
                fn read_input(c: Counter): async i32 {{ yield_now(); return c.value; }}
                fn parent(c: Counter): async i32 {{
                    let x = spawn(read_input(c));
                    let y = spawn(read_input(c));
                    return {waits};
                }}
            "#
            );
        verify(&source, Ok((8, "4\n")));
    }
}

#[test]
fn forwarding_an_owned_input_still_allows_siblings_and_early_return() {
    for (flag, work, result) in [
        ("false", "let sibling = spawn(pause()); sibling.join();", 4),
        ("false", "if flag { return 1; }", 4),
        ("true", "if flag { return 1; }", 1),
    ] {
        let source = async_field_program(&format!(
            "var a = Counter.new(4); return parent(a, {flag});"
        )) + &format!(
            r#"
            fn read_child(a: Counter): async i32 {{ pause(); return a.value; }}
            fn parent(a: Counter, flag: bool): async i32 {{
                let child = spawn(read_child(a));
                {work}
                return child.join();
            }}
        "#
        );
        verify(&source, Ok((result, "4\n")));
    }
}
