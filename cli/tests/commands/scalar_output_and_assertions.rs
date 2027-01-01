use super::*;

#[test]
fn scalar_c_abi_requires_an_explicit_unsafe_scope() {
    let project = Project::new(include_str!("../../../examples/ffi/main.cl"));
    let result = project.run(&["run", "main.cl"]);
    assert_eq!(result.status.code(), Some(7), "{:?}", result.stderr);
    let result = project.run(&["eval", "main.cl"]);
    assert!(!result.status.success());
    assert!(String::from_utf8_lossy(&result.stderr).contains("ForeignFunction"));
    for (source, code) in [
        (
            "extern \"C\" fn abs(n: i32): i32; fn main(): i32 {return abs(-7);}",
            "E0500",
        ),
        ("extern \"C\" fn bad(n: str): i32; fn main() {}", "E0505"),
        ("extern \"C\" fn bad(n: i128); fn main() {}", "E0505"),
    ] {
        fs::write(project.0.join("main.cl"), source).unwrap();
        let result = project.run(&["check", "main.cl"]);
        let diagnostics = String::from_utf8_lossy(&result.stderr);
        assert!(
            !result.status.success() && diagnostics.contains(code),
            "{source}: {diagnostics}"
        );
    }
}

#[cfg(unix)]
#[test]
fn c_abi_links_a_project_library_and_imports_nested_modules() {
    let project = Project::new("mod device; fn main(): i32 {unsafe* {return device.bump(2);}}");
    fs::write(
        project.0.join("device.cl"),
        "#[link(\"device\")] pub extern \"C\" { fn bump(value:i32):i32; }",
    )
    .unwrap();
    fs::write(
        project.0.join("device.c"),
        "#include <stdint.h>\nint32_t bump(int32_t value) { return value + 5; }\n",
    )
    .unwrap();
    fs::write(
        project.0.join("Clust.toml"),
        "[package]\nname='device-example'\nentry='main.cl'\n[ffi]\nlibrary_paths=['.']\n",
    )
    .unwrap();
    for (tool, arguments) in [
        ("cc", vec!["-c", "device.c", "-o", "device.o"]),
        ("ar", vec!["rcs", "libdevice.a", "device.o"]),
    ] {
        let output = Command::new(tool)
            .current_dir(&project.0)
            .args(arguments)
            .output()
            .unwrap();
        assert!(output.status.success(), "{:?}", output.stderr);
    }
    let result = project.run(&["run", "."]);
    assert_eq!(result.status.code(), Some(7), "{:?}", result.stderr);
}

#[cfg(unix)]
#[test]
fn c_host_calls_exported_clust_static_library() {
    let project = Project::new("pub extern \"C\" fn increment(value:i32):i32 {return value+5;}");
    let built = project.run(&[
        "build",
        "main.cl",
        "--emit=staticlib",
        "-o",
        "libclust_example.a",
    ]);
    assert!(built.status.success(), "{:?}", built.stderr);
    fs::write(project.0.join("host.c"), "#include <stdint.h>\nextern int32_t increment(int32_t value);\nint main(void) { return increment(2)==7 ? 0 : 1; }").unwrap();
    let mut command = Command::new("cc");
    command.current_dir(&project.0).args([
        "host.c",
        "libclust_example.a",
        "-lpthread",
        "-ldl",
        "-lm",
        "-o",
        "host",
    ]);
    #[cfg(target_os = "macos")]
    command.args(["-lSystem", "-liconv"]);
    let linked = command.output().unwrap();
    assert!(linked.status.success(), "{:?}", linked.stderr);
    assert!(Command::new(project.0.join("host"))
        .status()
        .unwrap()
        .success());
}

#[test]
fn scalar_output_and_assertions_preserve_partial_and_complete_cleanup() {
    let prefix =
        "class Item {label:i32;new(label:i32) {self.label=label;} drop() {println(self.label);}}";
    for (constructor, expected, status) in [
        (
            "self.first=Item.new(1);self.second=Item.new(2);",
            "3\n1\n2\n",
            0,
        ),
        (
            "self.first=Item.new(1);self.second=Item.new(2);assert(false);",
            "2\n1\n",
            101,
        ),
    ] {
        let source=format!("{prefix} class Pair {{first:Item;second:Item;new() {{{constructor}}} drop() {{println(3);}}}} fn main() {{let pair=Pair.new();}} ");
        let project = Project::new(&source);
        for release in [false, true] {
            let mut command = Command::new(env!("CARGO_BIN_EXE_clust"));
            command.current_dir(&project.0).args(["run", "main.cl"]);
            if release {
                command.arg("--release");
            }
            let output = command.output().unwrap();
            assert_eq!(
                output.status.code(),
                Some(status),
                "{}",
                String::from_utf8_lossy(&output.stderr)
            );
            assert_eq!(String::from_utf8_lossy(&output.stdout), expected);
        }
    }
    let project=Project::new("fn main() {print(\"value=\");println(7);println(true);println('x');println(1.5);assert(true);}");
    for args in [
        &["emit-llvm", "main.cl"][..],
        &["--by-rust-compile", "emit-llvm", "main.cl"][..],
    ] {
        let ir = project.run(args);
        assert_eq!(ir.status.code(), Some(1));
        assert_eq!(
            String::from_utf8_lossy(&ir.stderr).trim(),
            "unsupported scalar output type"
        );
    }
    let output = project.run(&["run", "main.cl", "--by-rust-compile"]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(
        String::from_utf8_lossy(&output.stdout),
        "value=7\ntrue\nx\n1.5\n"
    );
}

#[cfg(feature = "legacy-interop-tests")]
#[test]
fn rust_adapters_allow_unsafe_calls_without_source_unsafe_and_unwind_through_clust() {
    let declarations="#[rust(\"support.increment\")] #[safety(\"value must be nonnegative\")] extern \"Rust\" unsafe fn increment(value:i32)->i32; #[rust(\"support.calls\")] extern \"Rust\" fn calls()->i32;";
    let project=Project::new(&format!("{declarations} fn main()->i32 {{let f=increment;let value=f(6);assert(calls()==1);return value;}}"));
    fs::create_dir(project.0.join("support")).unwrap();
    fs::write(
        project.0.join("support/Cargo.toml"),
        "[package]\nname='support'\nversion='0.1.0'\nedition='2021'\n[lib]\npath='lib.rs'\n",
    )
    .unwrap();
    fs::write(project.0.join("support/lib.rs"),"use std::sync::atomic::{AtomicI32,Ordering};static CALLS:AtomicI32=AtomicI32::new(0);pub unsafe fn increment(value:i32)->i32 {assert!(value>=0);CALLS.fetch_add(1,Ordering::SeqCst);value+1} pub fn calls()->i32 {CALLS.load(Ordering::SeqCst)} pub fn fail()->i32 {panic!(\"adapter failure\")} ").unwrap();
    fs::write(project.0.join("Clust.toml"),"[package]\nname='adapter-test'\nentry='main.cl'\n[dependencies]\nsupport={path='support'}\n").unwrap();
    for args in [
        vec!["run"],
        vec!["run", "--release"],
        vec!["run", "--release", "--overflow-checks=off"],
    ] {
        let output = Command::new(env!("CARGO_BIN_EXE_clust-legacy-test"))
            .current_dir(&project.0)
            .args(args)
            .output()
            .unwrap();
        assert_eq!(
            output.status.code(),
            Some(7),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
    }
    let output = Command::new(env!("CARGO_BIN_EXE_clust-legacy-test"))
        .current_dir(&project.0)
        .args(["emit-rust"])
        .output()
        .unwrap();
    assert!(output.status.success());
    let generated = String::from_utf8_lossy(&output.stdout);
    assert!(generated.contains("unsafe {support::increment(a0)}"));
    assert!(generated.contains("Safety contract: value must be nonnegative"));
    let output = Command::new(env!("CARGO_BIN_EXE_clust-legacy-test"))
        .current_dir(&project.0)
        .args(["eval"])
        .output()
        .unwrap();
    assert!(!output.status.success());
    assert!(String::from_utf8_lossy(&output.stderr).contains("ForeignFunction"));
    fs::write(project.0.join("main.cl"),"#[rust(\"support.fail\")] extern \"Rust\" fn fail()->i32;class Guard {new() {} drop() {println(99);}} fn main()->i32 {let guard=Guard.new();return fail();}").unwrap();
    let output = Command::new(env!("CARGO_BIN_EXE_clust-legacy-test"))
        .current_dir(&project.0)
        .args(["run"])
        .output()
        .unwrap();
    assert_eq!(
        output.status.code(),
        Some(101),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(String::from_utf8_lossy(&output.stdout), "99\n");
}

#[test]
fn approved_runtime_features_execute_in_both_native_profiles() {
    for (source,expected,output) in [
        (include_str!("../../../examples/clust_vec/main.cl").to_owned(),9,String::new()),
        (include_str!("../../../examples/clust_animals/main.cl").to_owned(),5,"20\n10\n30\n10\n".to_owned()),
        (include_str!("../../../examples/clust_dynamic/main.cl").to_owned(),14,String::new()),
        ("use core.string.{String};fn main():i32 {var s=String.new(\"é\");assert(s.byte_at(1)==169);s.push('🌍');assert(s.len()==6);assert(s.char_count()==2);s.clear();assert(s.is_empty());s.append(\"ok\");return s.len() as i32;}".to_owned(),2,String::new()),
        (include_str!("../../../examples/clust_string/main.cl").to_owned(),0,"Hello, 🌍\n".to_owned()),
        (include_str!("../../../examples/clust_weak/main.cl").to_owned(),7,"9\n7\n".to_owned()),
        (include_str!("../../../examples/clust_closures/main.cl").to_owned(),7,String::new()),
        (include_str!("../../../examples/clust_generic_inheritance/main.cl").to_owned(),7,String::new()),
        (include_str!("../../../examples/clust_generic_dynamic/main.cl").to_owned(),10,String::new()),
        (include_str!("../../../examples/clust_captures/main.cl").to_owned(),7,"7\n4\n".to_owned()),
        (include_str!("../../../examples/clust_iteration/main.cl").to_owned(),16,"8\n9\n".to_owned()),
        (include_str!("../../../examples/clust_weak_backedge/main.cl").to_owned(),7,"1\n2\n".to_owned()),
        ("use core.vec.{Vec};use core.option.{Option};class Item {pub value:i32;new(n:i32) {self.value=n;} drop() {println(self.value);}} fn main(): i32 {var items=Vec<Item>.new();var n=0;while n<10 {items.push(Item.new(n));n+=1;} items.reserve(32);return match items.pop() {Option.Some(last)=>last.value,Option.None=>0};}".to_owned(),9,"9\n0\n1\n2\n3\n4\n5\n6\n7\n8\n".to_owned()),
    ] {
        let project=Project::new(&source);
        for release in [false,true] {
            let mut command=Command::new(env!("CARGO_BIN_EXE_clust"));
            command.current_dir(&project.0).args(["run","main.cl"]);
            if release {command.arg("--release");}
            let result=command.output().unwrap();
            assert_eq!(result.status.code(),Some(expected),"{}",String::from_utf8_lossy(&result.stderr));
            assert_eq!(String::from_utf8_lossy(&result.stdout),output);
        }
    }
    let project=Project::new("use core.vec.{Vec};class Item {pub value:i32;new(n:i32) {self.value=n;}} fn main(): i32 {var items=Vec<Item>.new();items.push(Item.new(7));let borrowed=items.at(0);items.push(Item.new(8));return borrowed.value;}");
    let result = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .args(["check", "main.cl"])
        .output()
        .unwrap();
    assert!(!result.status.success());
    assert!(
        String::from_utf8_lossy(&result.stderr).contains("E0381"),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
}

#[test]
fn borrow_diagnostics_show_origin_creation_and_later_use() {
    let source = "mod lib;use crate.lib.{Cell, id};\nfn main(): i32 {\nvar a=Cell.new(1);\nlet source=a;\nlet b=id(source);\na=Cell.new(2);\nreturn b.value*10+a.value;\n}";
    let project = Project::new(source);
    fs::write(
        project.0.join("lib.cl"),
        "pub class Cell {pub value:i32;new(n:i32) {self.value=n;}}\npub fn id<T>(x:T): T {return x;}",
    )
    .unwrap();
    // A same-scope rebind preserves the previous object even through a generic call.
    let result = project.run(&["run", "main.cl"]);
    assert_eq!(result.status.code(), Some(12), "{:?}", result.stderr);
    // The branch can redirect the name while the previous object stays alive.
    fs::write(
        project.0.join("main.cl"),
        source.replace("a=Cell.new(2);", "if a.value==1 {a=Cell.new(2);}"),
    )
    .unwrap();
    let result = project.run(&["run", "main.cl"]);
    assert_eq!(result.status.code(), Some(12), "{:?}", result.stderr);
    // Replacing a physical field still invalidates its outstanding path.
    fs::write(
        project.0.join("main.cl"),
        r#"mod lib;use crate.lib.{Cell, id};
fn main(): i32 {
var a=Box.new(Cell.new(1));
let source=a.child;
let b=id(source);
a.child=Cell.new(2);
return b.value*10+a.child.value;
}
class Box {pub child: Cell;new(c:Cell){self.child=c;}}"#,
    )
    .unwrap();
    let output = project.run(&["check", "main.cl"]);
    assert!(!output.status.success());
    let message = String::from_utf8_lossy(&output.stderr);
    for expected in [
        "error[E0381]",
        "main.cl:3:",
        "main.cl:5:",
        "main.cl:7:",
        "borrowed target 'a' originates here",
        "the borrow is created here",
        "this later use keeps the borrow live",
    ] {
        assert!(message.contains(expected), "missing {expected}: {message}");
    }
}

#[test]
fn var_parameters_reject_temporary_arguments() {
    let project =
        Project::new("fn bump(var n: i32) { n += 1; }\nfn main(): i32 {\nbump(4);\nreturn 0;\n}");
    let output = project.run(&["check", "main.cl"]);
    assert!(!output.status.success());
    let message = String::from_utf8_lossy(&output.stderr);
    for expected in [
        "error[E0317]",
        "main.cl:3:",
        "a `var` parameter needs a mutable argument",
        "var t = ...; bump(t);",
    ] {
        assert!(message.contains(expected), "missing {expected}: {message}");
    }
}

#[test]
fn var_value_parameters_update_the_caller_in_both_native_backends() {
    let project = Project::new(
        "class C { pub v: i32; new(v: i32) { self.v = v; } }
         fn swap(var a: i32, var b: i32) { let t = a; a = b; b = t; }
         fn bump(var n: i32) { n += 1; }
         fn main(): i32 {
             var x = 1; var y = 2; swap(x, y);
             var numbers = {1, 2}; bump(numbers[1]);
             var c = C.new(5); bump(c.v);
             return x * 1000 + y * 100 + numbers[1] * 10 + c.v;
         }",
    );
    agree_in_all_backends(&project, 2136);
}

/// Runs `main.cl` with the LLVM backend, the reference evaluator and the Rust
/// fallback, and checks that all three produce `expected`.
fn agree_in_all_backends(project: &Project, expected: i64) {
    let status = expected.rem_euclid(256) as i32;
    let llvm = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_RUSTC", project.0.join("missing-rustc"))
        .env("CLUST_CARGO", project.0.join("missing-cargo"))
        .args(["run", "main.cl"])
        .output()
        .unwrap();
    assert_eq!(
        llvm.status.code(),
        Some(status),
        "{}",
        String::from_utf8_lossy(&llvm.stderr)
    );
    let eval = project.run(&["eval", "main.cl"]);
    let printed = String::from_utf8_lossy(&eval.stdout);
    assert!(printed.contains(&format!("raw: {expected} ")), "{printed}");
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
    assert_eq!(fallback.status.code(), Some(status));
}

#[test]
fn local_parameter_copies_and_class_rebinding_agree_in_all_backends() {
    let project = Project::new(
        "class C { pub v: i32; new(v: i32) { self.v = v; } }
         fn promoted(input: i32): i32 { var n = input; n += 1; return n; }
         fn shadowed(input: i32): i32 { var n = input; n *= 2; return n; }
         fn first(input: {i32; 3}): i32 { var xs = input.copy(); xs[0] += 5; return xs[0]; }
         fn main(): i32 {
             let a = 4;
             let values = {1, 2, 3};
             var p = C.new(1); var q = C.new(2);
             var alias = p; alias.v += 10; alias = q; alias.v += 100;
             let calls = promoted(a) * 100000 + shadowed(a) * 10000 + first(values) * 1000;
             return calls + a * 100 + values[0] * 10 + p.v + q.v;
         }",
    );
    // 5, 8 and 6 come from the callees; the caller's 4 and 1 are unchanged;
    // p.v is 11 and q.v is 102.
    agree_in_all_backends(
        &project,
        5 * 100_000 + 8 * 10_000 + 6 * 1000 + 400 + 10 + 11 + 102,
    );
}

#[test]
fn class_parameter_promotion_suggests_a_var_parameter() {
    let project = Project::new(
        "class C { pub v: i32; new(v: i32) { self.v = v; } }\nfn f(c: C): i32 {\nvar c;\nc.v += 1;\nreturn c.v;\n}\nfn main(): i32 { let c = C.new(1); return f(c); }",
    );
    let output = project.run(&["check", "main.cl"]);
    assert!(!output.status.success());
    let message = String::from_utf8_lossy(&output.stderr);
    for expected in [
        "error[E0317]",
        "cannot promote a borrowed binding",
        "main.cl:3:",
        "`var c: T`",
    ] {
        assert!(message.contains(expected), "missing {expected}: {message}");
    }
}

#[test]
fn large_read_only_values_agree_in_all_backends() {
    let project = Project::new(
        "fn sum(xs: {i64; 8}): i64 { var t: i64 = 0; var i: usize = 0; while i < 8 { t += xs[i]; i += 1; } return t; }
         fn bumped(input: {i64; 8}): i64 { var xs = input.copy(); xs[0] += 100; return sum(xs); }
         fn twice(f: ({i64; 8}) => i64, xs: {i64; 8}): i64 { return f(xs) * 2; }
         fn main(): i32 {
             var a: {i64; 8} = {1, 2, 3, 4, 5, 6, 7, 8};
             let total = sum(a) + bumped(a) * 100 + twice(sum, a) * 100000 + a[0];
             return total as i32;
         }",
    );
    agree_in_all_backends(&project, 7_213_637);
    let ir = project.run(&["emit-llvm", "main.cl"]);
    let ir = String::from_utf8_lossy(&ir.stdout);
    assert!(
        ir.contains("ptr noalias readonly dereferenceable(64) %a"),
        "{ir}"
    );
}

#[test]
fn explicit_array_copies_preserve_the_argument() {
    // `bump_sum` works on a private copy. `keep` reads its parameter after copying it, so it
    // keeps the read-only ABI. The caller's array never changes.
    let project = Project::new(
        "fn bump_sum(input: {i64; 8}): i64 { var xs = input.copy(); xs[0] += 100; var t: i64 = 0; var i: usize = 0; while i < 8 { t += xs[i]; i += 1; } return t; }
         fn keep(xs: {i64; 8}): i64 { let first = xs[0]; var ys = xs.copy(); ys[0] += 5; return first + ys[0] + xs[0]; }
         fn twice(xs: {i64; 8}): i64 { return bump_sum(xs) + bump_sum(xs) + xs[0]; }
         fn main(): i32 {
             var a: {i64; 8} = {1, 2, 3, 4, 5, 6, 7, 8};
             let s1 = bump_sum(a);
             let s2 = bump_sum(a);
             let b = a;
             let s3 = bump_sum(b);
             let total = s1 + s2 + s3 + a[0] + keep(a) + twice(a);
             return total as i32;
         }",
    );
    agree_in_all_backends(&project, 690);
    let ir = project.run(&["emit-llvm", "main.cl"]);
    let ir = String::from_utf8_lossy(&ir.stdout);
    assert!(ir.contains("ptr noalias dereferenceable(64) %a"), "{ir}");
    assert!(
        ir.contains("ptr noalias readonly dereferenceable(64) %a"),
        "{ir}"
    );
}

#[test]
fn borrowed_parameters_are_marked_noalias() {
    let project = Project::new(
        "class C { pub v: {i64; 4}; new() { self.v = {1, 2, 3, 4}; } }
         fn grow(var c: C, r: C) { c.v[0] += r.v[1]; }
         fn scale(var xs: {i64; 4}) { xs[0] *= 2; }
         fn main(): i32 { var c = C.new(); let r = C.new(); grow(c, r); scale(c.v); return c.v[0] as i32; }",
    );
    agree_in_all_backends(&project, 6);
    let ir = project.run(&["emit-llvm", "main.cl"]);
    let ir = String::from_utf8_lossy(&ir.stdout);
    for expected in [
        "ptr noalias %fault",
        "ptr noalias %a",
        "ptr noalias readonly %a",
    ] {
        assert!(ir.contains(expected), "missing {expected}: {ir}");
    }
}

#[test]
fn a_fault_leaves_a_copied_in_argument_unchanged_in_native_backends() {
    // The destructor runs while the fault propagates and checks that the
    // caller's place still holds the value from before the call.
    let project = Project::new(
        "class Guard { pub v: i32; new(v: i32) { self.v = v; } drop() { assert(self.v == 1); print(7); } }
         fn set_then_fail(var n: i32) { n = 5; assert(n == 0); }
         fn main(): i32 { var g = Guard.new(1); set_then_fail(g.v); return g.v; }",
    );
    let llvm = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_RUSTC", project.0.join("missing-rustc"))
        .env("CLUST_CARGO", project.0.join("missing-cargo"))
        .args(["run", "main.cl"])
        .output()
        .unwrap();
    assert_eq!(String::from_utf8_lossy(&llvm.stdout), "7");
    assert_eq!(llvm.status.code(), Some(101));
    let source = project.run(&["emit-rust", "main.cl"]);
    assert!(source.status.success());
    fs::write(project.0.join("fallback.rs"), &source.stdout).unwrap();
    let rustc = std::env::var("RUSTC").unwrap_or_else(|_| "rustc".into());
    let compiled = Command::new(rustc)
        .current_dir(&project.0)
        .args(["--edition", "2021", "-O", "fallback.rs", "-o", "fallback"])
        .output()
        .unwrap();
    assert!(compiled.status.success());
    let fallback = Command::new(project.0.join("fallback")).output().unwrap();
    assert_eq!(String::from_utf8_lossy(&fallback.stdout), "7");
    assert_eq!(fallback.status.code(), Some(101));
}

const DISJOINT: &str = "class Account { pub balance: i64; new(b: i64) { self.balance = b; } }
fn mix(var a: {i64; 4}, var b: {i64; 4}) { a[0] += b[0]; b[1] += 1; }
fn add(var a: {i64; 4}, b: {i64; 4}) { a[2] += b[2]; }
fn shift(var a: Account, var b: Account) { a.balance -= 1; b.balance += 1; }
fn pick(n: usize): usize { return n; }
fn main(): i32 {
    var v: {{i64; 4}; 3} = {{1, 2, 3, 4}, {5, 6, 7, 8}, {9, 10, 11, 12}};
    var xs = {Account.new(10), Account.new(20)};
    let i = pick(0);
    let j = pick(J);
    mix(v[i], v[j]);
    add(v[j], v[i]);
    mix(v[i], v[i + 1]);
    shift(xs[i], xs[j]);
    return (v[0][0] * 1000 + v[1][1] * 100 + v[1][2] * 10 + xs[0].balance) as i32;
}";

#[test]
fn distinct_array_elements_agree_in_all_backends() {
    let project = Project::new(&DISJOINT.replace("J", "1"));
    agree_in_all_backends(&project, 11_909);
    // `v[i]` and `v[i + 1]` are provably distinct and need no check.
    let ir = project.run(&["emit-llvm", "main.cl"]);
    let ir = String::from_utf8_lossy(&ir.stdout);
    assert_eq!(ir.matches("\ndisjoint_ok").count(), 3, "{ir}");
}

#[test]
fn equal_indices_trap_in_native_backends() {
    let project = Project::new(&DISJOINT.replace("J", "0"));
    let llvm = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_RUSTC", project.0.join("missing-rustc"))
        .env("CLUST_CARGO", project.0.join("missing-cargo"))
        .args(["run", "main.cl"])
        .output()
        .unwrap();
    assert_eq!(llvm.status.code(), Some(101));
    let stderr = String::from_utf8_lossy(&llvm.stderr);
    assert!(
        stderr.contains("Clust panic: `v[i], v[j]` select the same array element"),
        "{stderr}"
    );
    let source = project.run(&["emit-rust", "main.cl"]);
    assert!(source.status.success());
    fs::write(project.0.join("fallback.rs"), &source.stdout).unwrap();
    let rustc = std::env::var("RUSTC").unwrap_or_else(|_| "rustc".into());
    let compiled = Command::new(rustc)
        .current_dir(&project.0)
        .args(["--edition", "2021", "-O", "fallback.rs", "-o", "fallback"])
        .output()
        .unwrap();
    assert!(compiled.status.success());
    let fallback = Command::new(project.0.join("fallback")).output().unwrap();
    assert_eq!(fallback.status.code(), Some(101));
    assert!(String::from_utf8_lossy(&fallback.stderr).contains("select the same array element"));
}

#[test]
fn native_shared_snapshot_with_returned_array_and_async_never() {
    let project = Project::new(
        r#"fn serve(): async ! { loop { yield_now(); } }
           fn make(flag: bool): Array<i32> {
               if flag { return [5, 6]; }
               return [];
           }
           fn main(): i32 {
               let stats = shared { requests: 0u64, errors: 0u64 };
               let failed = true;
               stats.edit(s => { s.requests += 1; if failed { s.errors += 1; } });
               let errors = stats.read(s => s.errors);
               stats.edit(s => { s.errors += 1; });
               var a = make(true);
               a.push(2);
               let text: string = "é";
               assert(text == "é");
               return a[0] + a[2] + (errors as i32) + (text.len() as i32);
           }"#,
    );
    let result = project.run(&["run", "main.cl"]);
    assert_eq!(
        result.status.code(),
        Some(10),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
}

#[test]
fn native_copy_only_array_elements() {
    let project = Project::new(
        r#"[Copy] struct Row { pub id: i32; new(n: i32) { self.id = n; } }
        fn duplicate<T: Copy>(a: Array<T>): Array<T> { return a.copy(); }
        fn main(): i32 {
            var a: Array<Row> = [Row.new(3)];
            var b = duplicate(a);
            b[0].id = 7;
            var x = [Row.new(1)];
            var y = x.copy();
            y[0].id = 4;
            assert(x[0].id == 1);
            return a[0].id * 10 + b[0].id;
        }"#,
    );
    agree_in_all_backends(&project, 37);
}

#[test]
fn immutable_string_slices_agree_in_all_backends() {
    let project = Project::new(
        r#"fn main(): i32 {
            let text: string = "AéZ";
            let middle = text.copy().slice(1,3);
            assert(middle == "é");
            assert(text.starts_with("Aé"));
            assert(text.ends_with("éZ"));
            assert(!text.ends_with("longer"));
            assert(text.slice(4,4).is_empty());
            return text[3] as i32;
        }"#,
    );
    agree_in_all_backends(&project, 90);
    fs::write(
        project.0.join("main.cl"),
        r#"fn main(): i32 { return "é".slice(0,1).len() as i32; }"#,
    )
    .unwrap();
    let result = project.run(&["run", "main.cl"]);
    assert_eq!(result.status.code(), Some(101));
}

#[test]
fn inferred_arrays_grow_through_aliases_and_copy_independently() {
    let p = Project::new(
        r#"fn make(): Array<i32> {
        var items = [];
        items.push(3);
        return items;
    }
    fn main(): i32 {
        var items = [1,2];
        var alias = items;
        if true { alias.push(5); }
        var copy = items.copy();
        copy.push(7);
        let empty = make();
        assert(items.len()==3);
        assert(empty[0]==3);
        return items[2] + copy[3];
    }"#,
    );
    agree_in_all_backends(&p, 12);
}

#[test]
fn dynamic_string_concatenation_keeps_returned_slices_alive() {
    let p = Project::new(
        r#"fn join(a:string,b:string):string {return a+b;}
    fn main():i32 {
        let value=join("aé","b");
        assert(value=="aé"+"b");
        let slice=value.slice(1,3);
        assert(join("","abc")=="abc");
        assert(slice=="é");
        return value.len() as i32;
    }"#,
    );
    agree_in_all_backends(&p, 4);
}

#[test]
fn array_arguments_follow_the_declared_parameter_type() {
    let p = Project::new(
        r#"fn main():i32 {
        let a=[3,4];
        let b=a;
        return first(b)+first([5])+size([]);
    }
    fn first(xs:Array<i32>):i32 {return xs[0];}
    fn size(xs:Array<i32>):i32 {return xs.len() as i32;}"#,
    );
    agree_in_all_backends(&p, 8);
}

#[test]
fn empty_string_joins_preserve_one_evaluation_without_runtime_storage() {
    let project = Project::new(
        r#"fn next(var calls:i32):string {calls+=1;return "a"+"é";}
        fn main():i32 {
            var calls=0;
            let value="" + next(calls) + "";
            assert(value=="aé");
            return calls;
        }"#,
    );
    let ir = project.run(&["emit-llvm", "main.cl"]);
    assert!(
        ir.status.success(),
        "{}",
        String::from_utf8_lossy(&ir.stderr)
    );
    assert!(!String::from_utf8_lossy(&ir.stdout).contains("clust_text_join_v1"));
    agree_in_all_backends(&project, 1);
}
