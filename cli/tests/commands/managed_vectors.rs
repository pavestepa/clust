//! Exercise the real application grammar and native ownership ABI.
use super::*;

const ITEM: &str = r#"
class Item {
    pub id: i32;
    new(id: i32) { self.id = id; }
    drop() { print(self.id); }
}
"#;
const FAILING: &str = r#"
class Item {
    pub id: i32;
    new(id: i32) { self.id = id; }
    drop() { print(self.id); assert(self.id != 4); }
}
"#;

fn native(project: &Project, mode: &str, action: &str) -> Output {
    Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_RUSTC", project.0.join("missing-rustc"))
        .env("CLUST_CARGO", project.0.join("missing-cargo"))
        .env("CLUST_PURO", mode)
        .args([action, "main.cl", "--release", "--overflow-checks=on"])
        .output()
        .unwrap()
}

fn traces(source: &str, expected: &str, trap: Option<&str>) {
    let project = Project::new(source);
    let eval = project.run(&["eval", "main.cl"]);
    let diagnostic = String::from_utf8_lossy(&eval.stderr);
    if let Some(reason) = trap {
        assert!(
            !eval.status.success() && diagnostic.contains(reason),
            "{diagnostic}"
        );
        assert_eq!(eval.stdout, expected.as_bytes());
    } else {
        assert!(eval.status.success(), "{diagnostic}");
        assert_eq!(
            String::from_utf8_lossy(&eval.stdout),
            format!("{expected}Integer(Integer {{ ty: I32, raw: 0 }})\n")
        );
    }
    let mut previous = None;
    for mode in ["off", "optimize"] {
        let run = native(&project, mode, "run");
        let err = String::from_utf8_lossy(&run.stderr);
        assert_eq!(
            String::from_utf8_lossy(&run.stdout),
            expected,
            "{mode}: {err}"
        );
        let status = match trap {
            None => 0,
            Some("DoublePanic") => 134,
            Some(_) => 101,
        };
        assert_eq!(run.status.code(), Some(status), "{mode}: {err}");
        assert_eq!(err.contains("Clust panic"), status == 101, "{err}");
        if let Some(old) = previous {
            assert_eq!(run.stderr, old);
        }
        previous = Some(run.stderr);
    }
}

#[test]
fn initialized_prefix_survives_growth_replacement_pop_and_clear() {
    traces(
        &format!(
            "{ITEM}{}",
            r#"
fn main(): i32 {
    var xs: Array<Item> = [];
    xs.clear();
    var i = 0;
    while i < 8 { xs.push(Item.new(i)); i += 1; }
    xs.reserve(64);
    xs.set(2, Item.new(8));
    xs[0] = Item.new(9);
    let last = xs.pop();
    print(0);
    xs.clear();
    xs.clear();
    print(0);
    xs.push(Item.new(3));
    return 0;
}"#
        ),
        "2009183456073",
        None,
    );
}

#[test]
fn enum_payload_and_child_vector_have_one_owner_each() {
    traces(
        &format!(
            "{ITEM}{}",
            r#"
enum Data { One(Item), Empty, Pair(Item, Item) }
class Row {
    pub id: i32;
    pub value: Data;
    new(id: i32, value: Data) { self.id = id; self.value = value; }
    drop() { print(self.id); }
}
fn main(): i32 {
    var rows: Array<Row> = [];
    rows.push(Row.new(1, Data.One(Item.new(2))));
    rows.push(Row.new(3, Data.Empty));
    rows.push(Row.new(4, Data.Pair(Item.new(5), Item.new(6))));
    var batches: Array<Array<Row>> = [];
    batches.push(rows);
    print(0);
    assert(batches[0].len() == 3);
    return 0;
}"#
        ),
        "0123456",
        None,
    );
}

#[test]
fn failed_constructor_unwinds_only_committed_fields_in_reverse() {
    traces(
        &format!(
            "{ITEM}{}",
            r#"
class Holder {
    pub first: Item;
    pub items: Array<Item>;
    pub last: Item;
    new(n: i32) {
        self.first = Item.new(1);
        var xs: Array<Item> = [];
        xs.push(Item.new(2));
        xs.push(Item.new(3));
        self.items = xs;
        assert(n == 1);
        self.last = Item.new(4);
    }
    drop() { print(8); }
}
fn main(): i32 { let outer = Item.new(7); let h = Holder.new(0); return 0; }
"#
        ),
        "2317",
        Some("Assertion"),
    );
}

#[test]
fn set_commits_before_drop_and_discards_an_out_of_bounds_argument() {
    for (index, old, expected, trap) in [(1, 4, "413", "Assertion"), (2, 2, "312", "Bounds")] {
        traces(
            &format!(
                "{FAILING}
fn main(): i32 {{
    var xs: Array<Item> = [];
    xs.push(Item.new(1)); xs.push(Item.new({old}));
    xs.set({index}, Item.new(3));
    print(0);
    return 0;
}}"
            ),
            expected,
            Some(trap),
        );
    }
}

#[test]
fn clear_drop_and_double_panic_follow_the_reference_cleanup_boundary() {
    for (tail, action, expected, trap) in [
        (3, "xs.clear();", "143", "Assertion"),
        (3, "print(0);", "0143", "Assertion"),
        (3, "assert(false);", "143", "DoublePanic"),
        (4, "xs.clear();", "144", "DoublePanic"),
    ] {
        traces(
            &format!(
                "{FAILING}
fn main(): i32 {{
    var xs: Array<Item> = [];
    xs.push(Item.new(1)); xs.push(Item.new(4)); xs.push(Item.new({tail}));
    {action}
    return 0;
}}"
            ),
            expected,
            Some(trap),
        );
    }
}

#[test]
fn weak_identity_survives_growth_and_expires_on_replacement() {
    traces(
        &format!(
            "{ITEM}{}",
            r#"
fn main(): i32 {
    var xs: Array<Item> = [];
    let item = Item.new(1);
    let handle: weak Item = item;
    xs.push(item);
    xs.reserve(200);
    assert(handle.is_alive());
    xs.set(0, Item.new(2));
    assert(!handle.is_alive());
    print(0);
    return 0;
}"#
        ),
        "102",
        None,
    );
}

#[test]
fn inherited_weak_identity_uses_the_concrete_payload() {
    let p = Project::new(include_str!(
        "../../../examples/clust_weak_identity/main.cl"
    ));
    for mode in ["off", "optimize"] {
        let result = native(&p, mode, "run");
        assert_eq!(
            result.status.code(),
            Some(14),
            "{}",
            String::from_utf8_lossy(&result.stderr)
        );
        assert_eq!(result.stdout, b"1\n9\n");
    }
}

#[test]
fn nested_destructor_prevents_packing_away_unobserved_fields() {
    traces(
        &format!(
            "{ITEM}{}",
            r#"
class Row {
    pub key: i32;
    pub value: Item;
    new(key: i32, value: Item) { self.key = key; self.value = value; }
}
fn main(): i32 {
    var rows: Array<Row> = [];
    var n = 0;
    while n < 6 { rows.push(Row.new(n, Item.new(n))); n += 1; }
    var index: usize = 0;
    var total = 0;
    while index < rows.len() { total += rows[index].key; index += 1; }
    assert(total == 15);
    print(9);
    return 0;
}
"#
        ),
        "9012345",
        None,
    );
}

#[test]
fn nested_owners_check_the_mask_width_before_emitting_any_shift() {
    for width in [64, 65] {
        let fields: String = (0..width - 1)
            .map(|i| format!("pub f{i}: i32;\n"))
            .collect();
        let init: String = (0..width - 1)
            .map(|i| format!("self.f{i} = {i};\n"))
            .collect();
        let source = format!(
            "{ITEM}
class Wide {{
    {fields}
    pub tail: Item;
    new() {{ {init} self.tail = Item.new(7); }}
}}
fn main(): i32 {{
    var rows: Array<Wide> = [];
    rows.push(Wide.new());
    return 0;
}}"
        );
        if width == 64 {
            traces(&source, "7", None);
        } else {
            let project = Project::new(&source);
            for mode in ["off", "optimize"] {
                let result = native(&project, mode, "emit-llvm");
                assert_eq!(result.status.code(), Some(1));
                assert!(result.stdout.is_empty());
                assert!(String::from_utf8_lossy(&result.stderr).contains("wider liveness mask"));
            }
        }
    }
}

#[test]
fn every_allocation_failure_releases_transferred_strings_and_live_prefix() {
    let source = r#"
use core.string.{String};
enum Kind { Word(String), End }
class Token {
    pub kind: Kind;
    new(kind: Kind) { self.kind = kind; }
}
fn token(): Token {
    var text = String.new("hello");
    text.append(" world");
    return Token.new(Kind.Word(text));
}
fn main(): i32 {
    var tokens: Array<Token> = [];
    var i = 0;
    while i < 10 { tokens.push(token()); i += 1; }
    tokens.reserve(100);
    tokens.set(2, token());
    let last = tokens.pop();
    tokens.push(Token.new(Kind.End));
    tokens.clear();
    tokens.push(token());
    return 0;
}
"#;
    let project = Project::new(source);
    fs::write(
        project.0.join("ledger.c"),
        include_str!("managed_allocations.c"),
    )
    .unwrap();
    for mode in ["off", "optimize"] {
        let ir = native(&project, mode, "emit-llvm");
        assert!(
            ir.status.success(),
            "{}",
            String::from_utf8_lossy(&ir.stderr)
        );
        let module = String::from_utf8(ir.stdout)
            .unwrap()
            .replace("@realloc(", "@count_realloc(")
            .replace("@free(", "@count_free(")
            .replace("@main(", "@clust_test_entry(");
        fs::write(project.0.join("module.ll"), module).unwrap();
        let link = Command::new("clang")
            .current_dir(&project.0)
            .args([
                "-O2",
                "-Wno-override-module",
                "module.ll",
                "ledger.c",
                "-o",
                "run",
            ])
            .output()
            .unwrap();
        assert!(
            link.status.success(),
            "{}",
            String::from_utf8_lossy(&link.stderr)
        );
        let run = |fail: usize| {
            Command::new(project.0.join("run"))
                .arg(fail.to_string())
                .output()
                .unwrap()
        };
        let first = run(0);
        assert!(first.status.success(), "{mode}: {first:?}");
        let allocations: usize = String::from_utf8(first.stdout)
            .unwrap()
            .trim()
            .parse()
            .unwrap();
        // Twelve strings, the vector's initial allocation and explicit reserve.
        assert!(allocations >= 14);
        for fail in 1..=allocations {
            let trial = run(fail);
            assert_eq!(
                trial.status.code(),
                Some(101),
                "{mode} failure {fail}: {trial:?}"
            );
            assert!(String::from_utf8_lossy(&trial.stderr).contains("Clust panic"));
            assert_eq!(trial.stdout, format!("{fail}\n").as_bytes());
        }
    }
}

#[test]
fn nested_destructor_receiver_ignores_constructor_storage_hint() {
    traces(
        r#"
class Note {
    pub n: usize;
    new(n: usize) { self.n = n; }
}
class Diagnostic {
    pub notes: Array<Note>;
    new() {
        let local: Array<Note> = [];
        self.notes = local;
    }
}
class Store {
    pub values: Array<Diagnostic>;
    new() {
        let values: Array<Diagnostic> = [];
        self.values = values;
    }
    pub fn add(var self) { self.values.push(Diagnostic.new()); }
}
fn main(): i32 {
    var store = Store.new();
    store.add();
    assert(store.values.len() == 1);
    return 0;
}
"#,
        "",
        None,
    );
}

#[test]
fn weak_vector_drop_uses_a_fresh_fault_flag_for_each_item() {
    let source = format!(
        "{FAILING}
fn main(): i32 {{
    var xs: Array<Item> = [];
    let item = Item.new(4);
    let handle: weak Item = item;
    xs.push(item);
    xs.push(Item.new(3));
    assert(handle.is_alive());
    xs.set(0, Item.new(2));
    return 0;
}}"
    );
    let project = Project::new(&source);
    for mode in ["off", "optimize"] {
        let output = native(&project, mode, "emit-llvm");
        let reference = Command::new(env!("CARGO_BIN_EXE_clust"))
            .current_dir(&project.0)
            .env("CLUST_PURO", mode)
            .args([
                "emit-llvm",
                "main.cl",
                "--release",
                "--overflow-checks=on",
                "--by-rust-compile",
            ])
            .output()
            .unwrap();
        assert!(output.status.success() && reference.status.success());
        assert!(output.stdout == reference.stdout, "{mode}");
        let result = native(&project, mode, "run");
        assert_eq!(result.status.code(), Some(101));
        assert_eq!(result.stdout, b"423");
    }
}
