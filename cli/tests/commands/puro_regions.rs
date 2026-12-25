use super::*;

fn invoke(p: &Project, mode: &str, action: &str, checks: bool) -> Output {
    Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&p.0)
        .env("CLUST_RUSTC", "/missing")
        .env("CLUST_CARGO", "/missing")
        .env("CLUST_PURO", mode)
        .args([
            action,
            "main.cl",
            "--release",
            if checks {
                "--overflow-checks=on"
            } else {
                "--overflow-checks=off"
            },
        ])
        .output()
        .unwrap()
}

fn compare(source: &str, checks: bool, code: i32) -> (String, Vec<u8>) {
    let p = Project::new(source);
    let ir = invoke(&p, "optimize", "emit-llvm", checks);
    assert!(
        ir.status.success(),
        "{}",
        String::from_utf8_lossy(&ir.stderr)
    );
    let baseline = invoke(&p, "off", "run", checks);
    let planned = invoke(&p, "optimize", "run", checks);
    assert_eq!(
        baseline.status.code(),
        Some(code),
        "{}",
        String::from_utf8_lossy(&baseline.stderr)
    );
    assert_eq!(
        planned.status,
        baseline.status,
        "{}",
        String::from_utf8_lossy(&planned.stderr)
    );
    assert_eq!(planned.stdout, baseline.stdout);
    assert_eq!(planned.stderr, baseline.stderr);
    (String::from_utf8(ir.stdout).unwrap(), planned.stdout)
}

const SCAN_OUTPUT: &[u8] = b"0\n1\n4\n1\n4\n3\n4\n3\n4\n4\n4\n4\n4\n4\n4\n4\n";

const SCAN: &str = r#"
fn seek(src:Array<u8>, offset:usize, ch:u8):usize {
    var cursor=offset;
    while cursor < src.len(){
        if src.at(cursor)==ch {return cursor;}
        cursor+=1;
    }
    return src.len();
}
fn main():i32 {
    var v:Array<u8>=[];
    println(seek(v,0,9));
    v.push(0);v.push(255);v.push(1);v.push(255);
    var n:usize=0;
    while n<7 { println(seek(v,n,255)); println(seek(v,n,3)); n+=1; }
    println(seek(v,18446744073709551615,0));
    return 0;
}"#;

#[test]
fn prove_search_recurrence_and_every_exit() {
    let (ir, stdout) = compare(SCAN, true, 0);
    assert!(ir.contains("call ptr @memchr"));
    assert_eq!(stdout, SCAN_OUTPUT);
    for variant in [
        SCAN.replace("cursor+=1", "cursor+=2"),
        SCAN.replace("return cursor", "return cursor+1"),
        SCAN.replace("==ch", "!=ch"),
        SCAN.replace("cursor+=1", "print(9);cursor+=1"),
        SCAN.replace("return src.len()", "return offset"),
    ] {
        let (ir, _) = compare(&variant, false, 0);
        assert!(!ir.contains("call ptr @memchr"), "{variant}");
    }
}

const STREAM: &str = r#"
fn sum(xs:Array<u64>):u64 {
    var x:u64=19;
    var i:usize=0;
    while i<xs.len(){x+=xs.at(i);i+=1;}
    return x;
}
fn bits(xs:Array<u64>):u64 {
    var x:u64=0;
    var i:usize=0;
    while i<xs.len(){x=x ^ xs.at(i);i+=1;}
    return x;
}
fn process(n:usize):u64 {
    var values:Array<u64>=[];
    var i:usize=0;
    var r:u64=0;
    while i<n {
        if i%7==0 {values.push(i as u64);}
        if i%2==0 {values.push((i as u64)*91);}
        if i%23==0 {r+=sum(values);}
        i+=1;
    }
    return sum(values)+bits(values)+r+(values.len() as u64);
}
fn main():i32 {
    var n:usize=0;
    while n<251 {println(process(n));n+=1;}
    println(process(8193));
    return 0;
}"#;

#[test]
fn stream_preserves_prefix_observers_multiple_pushes_and_empty_inputs() {
    let (ir, _) = compare(STREAM, false, 0);
    assert!(!ir.contains("call ptr @realloc"));
    let (ir, _) = compare(STREAM, true, 0);
    assert!(!ir.contains("call ptr @realloc"));
}

#[test]
fn unknown_observations_pin_the_entire_sequence() {
    for source in [
        STREAM.replace(
            "return sum(values)",
            "return (values.capacity() as u64)+sum(values)",
        ),
        STREAM.replace("return x;", "return x+1;"),
        STREAM.replace("x+=xs.at(i)", "x+=xs.at(xs.len()-1-i)"),
        STREAM.replace("var x:u64=19;", "print(4);var x:u64=19;"),
        STREAM.replace(
            "return sum(values)",
            "if values.len()>0 {values.set(0,7);}return sum(values)",
        ),
    ] {
        let (ir, _) = compare(&source, false, 0);
        assert!(ir.contains("call ptr @realloc"));
    }
}

#[test]
fn deferred_checked_overflow_cannot_overtake_a_producer_fault() {
    let code = STREAM.split("fn process").next().unwrap().to_owned()
        + r#"
    class Guard { new(){} drop(){print(7);} }
    fn main():i32{
        let g=Guard.new();
        var values:Array<u64>=[];
        values.push(18446744073709551615);
        print(8);
        assert(false);
        println(sum(values));
        return 0;
    }"#;
    let (ir, stdout) = compare(&code, true, 101);
    assert!(!ir.contains("call ptr @realloc"));
    assert_eq!(stdout, b"87");
    let (ir, stdout) = compare(&code, false, 101);
    assert!(!ir.contains("call ptr @realloc"));
    assert_eq!(stdout, b"87");
}

const VIEW: &str = r#"
use core.bytes.{pushText,matchText,appendRange,scanByte};
fn reader(data:Array<u8>):usize {return scanByte(data,0,98);}
fn section(src:Array<u8>, start:usize, n:usize):usize {
    var temp:Array<u8>=[];
    appendRange(temp,src,start,n);
    if matchText(temp,0,"bc") {return reader(temp);}
    return temp.len()+reader(temp);
}
fn main():i32{
    var a:Array<u8>=[];
    println(section(a,0,0));
    pushText(a,"abcd");
    var i:usize=0;
    while i<=4 {
        var j:usize=0;
        while j<=4-i {println(section(a,i,j));j+=1;}
        i+=1;
    }
    return 0;
}"#;

#[test]
fn borrow_range_bounds_repeated_uses_and_errors() {
    let (ir, _) = compare(VIEW, true, 0);
    assert!(ir.contains("%puro.view"));
    for call in [
        "section(a,5,0)",
        "section(a,3,2)",
        "section(a,1,18446744073709551615)",
    ] {
        let source = VIEW.replace("    return 0;", &format!("println({call});return 0;"));
        let (ir, _) = compare(&source, true, 101);
        assert!(ir.contains("%puro.view"));
    }
}

#[test]
fn mutation_capacity_and_repeated_append_require_ownership() {
    for extra in [
        "temp.push(7);",
        "println(temp.capacity());",
        "appendRange(temp,src,start,n);",
        "if n>0 {temp.set(0,7);}",
    ] {
        let (ir, _) = compare(
            &VIEW.replace("if matchText", &format!("{extra} if matchText")),
            false,
            0,
        );
        assert!(!ir.contains("%puro.view"));
    }
    let source = VIEW
        .replace("fn section(src:", "fn section(var src:")
        .replace("if matchText", "if n>0 {src.set(start,42);} if matchText");
    let (ir, _) = compare(&source, true, 0);
    assert!(!ir.contains("%puro.view"));
}

#[test]
fn nested_slots_reuse_and_unwind() {
    for bad in [false, true] {
        let code = format!(
            "class Guard {{new(){{}} drop(){{print(6);}}}}
            fn leaf(n:i32):async i32 {{yieldNow();assert(!{bad});return n+1;}}
            fn middle(n:i32):async i32 {{return leaf(n);}}
            fn outer(n:i32):async i32 {{return middle(n);}}
            fn main():async i32 {{let g=Guard.new();var n=0;while n<99 {{n=outer(n);}}return n;}}"
        );
        let (ir, out) = compare(&code, true, if bad { 101 } else { 99 });
        assert_eq!(ir.matches("%child.slot =").count(), 3);
        assert!(!ir.contains("call ptr @calloc"));
        assert_eq!(out, b"6");
    }
}

#[test]
fn inline_dynamic_folds_keep_the_index_and_side_effect_barriers() {
    let source = r#"
    fn process(n:usize):u32{
        var samples:Array<u32>=[];
        var i:usize=0;
        while i<n {if i%3==1 {samples.push((i as u32)*19);}i+=1;}
        var total:u32=17;
        var j:usize=0;
        while j<samples.len(){total+=samples.at(j);j+=1;}
        return total;
    }
    fn main():i32{var n:usize=0;while n<99{println(process(n));n+=1;}return 0;}"#;
    let (ir, _) = compare(source, false, 0);
    assert!(!ir.contains("call ptr @realloc"));
    for other in [
        source.replace("return total;", "return total+(j as u32);"),
        source.replace("j+=1", "print(2);j+=1"),
        source.replace("j+=1", "j+=2"),
    ] {
        let (ir, _) = compare(&other, false, 0);
        assert!(ir.contains("call ptr @realloc"));
    }
}

#[test]
fn stack_capacity_is_a_path_bound_and_resets_inside_loops() {
    let source = r#"
    fn main():i32 {
        var i:u64=0;
        while i<50 {
            var a:Array<u64>=[];
            if i%2==0 {a.push(i);} else {a.push(i+1);a.push(i);}
            a.push(9);
            a.set(0,i+4);
            println(a.at(0)+a.at(a.len()-1));
            i+=1;
        }
        return 0;
    }"#;
    let (ir, _) = compare(source, true, 0);
    assert!(ir.contains(" = alloca [3 x i64]") && ir.contains("%puro.stack"));
    for variant in [
        source.replace("a.push(9);", "while a.len()<100 {a.push(9);}"),
        source.replace("a.push(9);", "a.push(9);println(a.capacity());"),
    ] {
        let (ir, _) = compare(&variant, true, 0);
        assert!(!ir.contains("%puro.stack"));
    }
    let (ir, _) = compare(&source.replace("a.set(0", "a.set(9"), true, 101);
    assert!(ir.contains("%puro.stack"));
}

#[test]
fn suspension_pins_ranges_but_a_synchronous_consumer_can_borrow() {
    let source = VIEW
        .replace(
            "section(src:Array<u8>, start:usize, n:usize):usize",
            "section(src:Array<u8>, start:usize, n:usize):async usize",
        )
        .replace("if matchText", "yieldNow(); if matchText")
        .replace("main():i32", "main():async i32");
    let (ir, _) = compare(&source, true, 0);
    assert!(!ir.contains("%puro.view"));
}

#[test]
fn projected_stream_keeps_unused_field_effects_and_fault_location() {
    let source = r#"
        fn observe(x:u64):u64 {print(x);return x;}
        fn a(xs:Array<(u64,u64,u64)>):u64 {
            var n:u64=3;
            var i:usize=0;
            while i<xs.len(){n+=xs.at(i).1;i+=1;}
            return n;
        }
        fn b(xs:Array<(u64,u64,u64)>):u64 {
            var n:u64=37;
            var i:usize=0;
            while i<xs.len(){n=n ^ xs.at(i).2;i+=1;}
            return n;
        }
        fn main():i32 {
            var items:Array<(u64,u64,u64)>=[];
            var i:u64=0;
            while i<5 {items.push((observe(i),i+1,i*3));i+=1;}
            println(a(items));
            println(b(items));
            return 0;
        }"#;
    let (ir, stdout) = compare(source, false, 0);
    assert!(!ir.contains("call ptr @realloc"));
    assert_eq!(stdout, b"0123418\n37\n");
    let (ir, stdout) = compare(
        &source.replace("observe(i),", "observe(i)/((3 as u64)-i),"),
        false,
        101,
    );
    assert!(!ir.contains("call ptr @realloc"));
    assert_eq!(stdout, b"0123");
}

#[test]
fn copied_backing_storage_retires_only_after_its_last_use() {
    let code = include_str!("../../../performance/logquery/retention.cl")
        .replace("extern \"C\" fn snapshot(): i32;", "")
        .replace("extern \"C\" fn getchar(): i32;", "")
        .replace("unsafe* { snapshot(); }", "")
        .replace("unsafe* { control = getchar(); }", "control=4;");
    for (second, expected) in [("", true), ("assert(original.len()==bytes);", false)] {
        let source = code.replace("// SECOND_USE", second);
        let (ir, _) = compare(&source, true, 0);
        assert!(ir.contains("clust.resume"));
        let p = Project::new(&source);
        let output = Command::new(env!("CARGO_BIN_EXE_clust"))
            .current_dir(&p.0)
            .env("CLUST_PURO", "optimize")
            .env("CLUST_PURO_EXPLAIN", "1")
            .args(["emit-llvm", "main.cl", "--release"])
            .output()
            .unwrap();
        assert!(output.status.success());
        let log = String::from_utf8_lossy(&output.stderr);
        assert!(!log.contains("fallback") && !log.contains("rejected physical"));
        assert_eq!(log.contains("release copied source"), expected);
    }
}

#[test]
fn vector_writes_use_the_same_aggregate_abi_as_the_caller() {
    for element in ["(u64,u64,u64)", "(u8,u64,u64)"] {
        let source = format!(
            "fn main():i32{{
            var rows:Array<{element}>=[];
            rows.push((1,2,30000000001));
            println(rows.at(0).2+0);
            rows.set(0,(4,5,60000000007));
            println(rows.at(0).1+rows.at(0).2);
            return 0;
        }}"
        );
        let (_, stdout) = compare(&source, true, 0);
        assert_eq!(stdout, b"30000000001\n60000000012\n");
    }
}

#[test]
fn checked_sum_preserves_the_first_overflow_until_its_own_query() {
    let source = r#"
    fn sum(xs:Array<u8>):u8 {
        var n:u8=5;
        var i:usize=0;
        while i<xs.len(){n+=xs.at(i);i+=1;}
        return n;
    }
    class Guard { new(){} drop(){print(7);} }
    fn main():i32 {
        let g=Guard.new();
        var values:Array<u8>=[];
        println(sum(values));
        values.push(250);
        println(sum(values));
        values.push(1);
        print(3);
        values.push(0);
        values.push(6);
        println(values.len());
        println(sum(values));
        return 0;
    }"#;
    let (ir, stdout) = compare(source, true, 101);
    assert!(!ir.contains("call ptr @realloc"));
    assert_eq!(stdout, b"5\n255\n34\n7");
    let (ir, stdout) = compare(
        &source
            .replace("values.push(1);", "values.push(0);")
            .replace("values.push(6);", "values.push(0);"),
        true,
        0,
    );
    assert!(!ir.contains("call ptr @realloc"));
    assert_eq!(stdout, b"5\n255\n34\n255\n7");
    let (ir, _) = compare(
        &source.replace("n+=xs.at(i);", "let z=n+xs.at(i);n+=xs.at(i);"),
        true,
        101,
    );
    assert!(ir.contains("call ptr @realloc"));
}

#[test]
fn separate_random_access_vectors_can_demand_different_columns() {
    let source = r#"
    fn observe(n:u64):u64 {print(n); return n;}
    fn main():i32 {
        var a:Array<(u64,u64,u64)>=[];
        var b:Array<(u64,u64,u64)>=[];
        var i:u64=0;
        while i<10 {
            a.push((observe(i),i*2,i*3));
            b.push((i*5,i*6,i*7));
            i+=1;
        }
        a.set(6,(100,101,102));
        b.set(6,(200,201,202));
        var index:usize=0;
        while index<a.len(){
            let j = (index*7)%10;
            println(a.at(j).2+b.at(j).0);
            index+=1;
        }
        return 0;
    }"#;
    let (ir, stdout) = compare(source, true, 0);
    assert!(ir.contains(".column2(") && ir.contains(".column0("));
    assert_eq!(stdout, b"01234567890\n56\n32\n8\n64\n40\n16\n72\n302\n24\n");
    let (ir, _) = compare(&source.replace("a.at(j).2", "a.at(j).2+a.at(j).0"), true, 0);
    assert!(!ir.contains(".column2(") && ir.contains(".column0("));
    let (ir, _) = compare(&source.replace("a.at(j).2", "a.at(j+10).2"), true, 101);
    assert!(ir.contains(".column2("));
    let (ir, _) = compare(&source.replace("i*2,i*3", "i*2/(8-i),i*3"), true, 101);
    assert!(ir.contains(".column2("));
}

#[test]
fn byte_count_requires_zero_seed_and_both_back_edges() {
    let count = SCAN
        .replace("var cursor=offset;", "var total:usize=0;var cursor=offset;")
        .replace("return cursor;", "total+=1;")
        .replace("return src.len();", "return total;");
    let (ir, stdout) = compare(&count, true, 0);
    assert!(ir.contains("%bytes.total = phi"));
    assert_eq!(stdout, b"0\n2\n0\n2\n0\n1\n0\n1\n0\n0\n0\n0\n0\n0\n0\n0\n");
    for variant in [
        count.replace("total:usize=0", "total:usize=1"),
        count.replace("cursor+=1", "cursor+=2"),
        count.replace("==ch", "!=ch"),
        count.replace("total+=1", "print(9);total+=1"),
        count.replace("total+=1", "total+=2"),
        count.replace("return total", "return cursor"),
    ] {
        let (ir, _) = compare(&variant, true, 0);
        assert!(!ir.contains("%bytes.total = phi"), "{variant}");
    }
}

#[test]
fn guarded_stack_growth_requires_an_exclusive_bound_on_every_push() {
    let source = r#"
    fn main():i32 {
        var table:Array<u32>=[];
        table.reserve(256);
        while table.len()<256 { table.push(8); }
        table.set(255,17);
        println(table.at(255)+table.at(0));
        return 0;
    }"#;
    let (ir, stdout) = compare(source, true, 0);
    assert_eq!(stdout, b"25\n");
    assert!(ir.contains(" = alloca [256 x i32]"));
    assert!(!ir.contains("call ptr @realloc"));
    for variant in [
        source.replace("reserve(256)", "reserve(255)"),
        source.replace("len()<256", "len()<=256"),
        source.replace("table.push(8);", "table.push(8);table.push(8);"),
        source.replace("table.set", "println(table.capacity()); table.set"),
        source.replace("256", "1024"),
    ] {
        let (ir, _) = compare(&variant, true, 0);
        assert!(!ir.contains("%puro.stack"), "{variant}");
    }
}

#[test]
fn first_match_honors_each_lane_unaligned_suffixes_and_short_tails() {
    let source = SCAN.split("fn main").next().unwrap().to_owned()
        + r#"
    fn main():i32 {
        var v:Array<u8>=[];
        var n:usize=0;
        while n<25 {
            v.push(0);
            var position:usize=0;
            while position<v.len() {
                v.set(position,255);
                var start:usize=0;
                while start<=v.len()+1 {
                    let want=if start<=position {position} else {v.len()};
                    assert(seek(v,start,255)==want);
                    assert(seek(v,start,128)==v.len());
                    start+=1;
                }
                v.set(position,0);
                position+=1;
            }
            n+=1;
        }
        v.set(7,255);
        v.set(3,255);
        assert(seek(v,0,255)==3);
        assert(seek(v,2,255)==3);
        assert(seek(v,4,255)==7);
        return 0;
    }"#;
    let (ir, _) = compare(&source, true, 0);
    assert!(ir.contains("load <8 x i8>") && ir.contains("call ptr @memchr"));
}

#[test]
fn native_commands_use_puro_without_an_environment_override() {
    let project = Project::new(SCAN);
    let command = |action: &str| {
        let mut cmd = Command::new(env!("CARGO_BIN_EXE_clust"));
        cmd.current_dir(&project.0)
            .env_remove("CLUST_PURO")
            .env_remove("CLUST_PURO_EXPLAIN")
            .env_remove("CLUST_COMPILER_TIMINGS")
            .env("CLUST_RUSTC", "/missing")
            .env("CLUST_CARGO", "/missing")
            .args([action, "main.cl"]);
        cmd
    };
    for flags in [&[][..], &["--release"][..]] {
        let emit = |mode: Option<&str>| {
            let mut cmd = command("emit-llvm");
            if let Some(value) = mode {
                cmd.env("CLUST_PURO", value);
            }
            let output = cmd.args(flags).output().unwrap();
            assert!(output.status.success(), "{output:?}");
            assert!(output.stderr.is_empty(), "{output:?}");
            String::from_utf8(output.stdout).unwrap()
        };
        let default = emit(None);
        assert!(default.contains("call ptr @memchr("));
        assert_eq!(default, emit(Some("optimize")));
        let off = emit(Some("off"));
        assert_ne!(default, off);
        assert_eq!(off, emit(Some("analyze")));
    }

    for action in ["build", "run"] {
        let out = command(action)
            .env("CLUST_PURO_EXPLAIN", "1")
            .output()
            .unwrap();
        assert!(out.status.success(), "{out:?}");
        let trace = String::from_utf8(out.stderr).unwrap();
        assert!(trace.contains("verified byte search loop"), "{trace}");
        assert!(!trace.contains("PURO emission fallback"), "{trace}");
        if action == "run" {
            assert_eq!(out.stdout, SCAN_OUTPUT);
        }
    }
    let invalid = command("emit-llvm")
        .env("CLUST_PURO", "unknown")
        .output()
        .unwrap();
    assert!(!invalid.status.success());
    assert!(String::from_utf8_lossy(&invalid.stderr).contains("CLUST_PURO must be"));
}

fn checked_plan(source: &str) -> String {
    let p = Project::new(source);
    let output = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&p.0)
        .env("CLUST_RUSTC", "/missing")
        .env("CLUST_CARGO", "/missing")
        .env("CLUST_PURO", "optimize")
        .env("CLUST_PURO_EXPLAIN", "1")
        .args(["emit-llvm", "main.cl", "--release", "--overflow-checks=on"])
        .output()
        .unwrap();
    let trace = String::from_utf8(output.stderr).unwrap();
    assert!(output.status.success(), "{trace}");
    assert!(
        !trace.contains("rejected physical") && !trace.contains("emission fallback"),
        "{trace}"
    );
    trace
}

const CHECKED_RELAY: &str = r#"
fn total(v:Array<u8>):u8 {
    var n:u8=5;
    var j:usize=0;
    while j<v.len(){n+=v.at(j);j+=1;}
    return n;
}
fn read(v:Array<u8>):u8 {return total(v);}
fn report(v:Array<u8>):u8 {return read(v);}
class Guard { new(){} drop(){print(7);} }
fn main():i32 {
    let guard=Guard.new();
    var values:Array<u8>=[];
    var i:usize=0;
    while i<10 {values.push(25);i+=1;}
    print(3);
    println(report(values));
    return 0;
}"#;

#[test]
fn forwarded_prefix_at_the_integer_limit_preserves_overflow_and_cleanup() {
    assert!(checked_plan(CHECKED_RELAY).contains("proven checked prefix <= 255"));
    let (ir, out) = compare(CHECKED_RELAY, true, 0);
    assert!(!ir.contains("call ptr @realloc"));
    assert_eq!(out, b"3255\n7");
    let overflow = CHECKED_RELAY.replace("u8=5", "u8=6");
    assert!(checked_plan(&overflow).contains("deferred checked addition"));
    let (ir, out) = compare(&overflow, true, 101);
    assert!(!ir.contains("call ptr @realloc"));
    assert_eq!(out, b"37");
    let (_, out) = compare(
        &overflow.replace("print(3);", "print(3);assert(false);"),
        true,
        101,
    );
    assert_eq!(out, b"37");
    let (_, out) = compare(&overflow, false, 0);
    assert_eq!(out, b"30\n7");
}

#[test]
fn checked_prefix_requires_a_global_trip_bound_and_an_unmodified_observer() {
    let nested = CHECKED_RELAY.replace(
        "while i<10 {values.push(25);i+=1;}",
        "var t:usize=0;while t<2 {i=0;while i<10 {values.push(25);i+=1;}t+=1;}",
    );
    assert!(checked_plan(&nested).contains("deferred checked addition"));
    assert_eq!(compare(&nested, true, 101).1, b"37");
    let reset = CHECKED_RELAY.replace("i+=1;", "i=(i+1)%12;");
    assert!(checked_plan(&reset).contains("deferred checked addition"));
    for body in [
        "print(8);return total(v);",
        "return total(v)^1;",
        "if v.len()==1 {return 1;}return total(v);",
    ] {
        let changed = CHECKED_RELAY.replace("return total(v);", body);
        assert!(!checked_plan(&changed).contains("streaming reduction"));
        compare(&changed, true, 0);
    }
}

#[test]
fn narrowed_loop_entry_preserves_zero_trip_first_and_later_panics() {
    let source = r#"
        class Guard { new(){} drop(){print(9);} }
        fn step(seed:u16, count:usize):u16 {
            var n=seed;
            var i:usize=0;
            while i<count { n=(n*31+3)&255; i+=1; }
            return n;
        }
        fn main():i32 {
            let g=Guard.new();
            println(step(65535,0));
            println(step(1,8));
            println(step(65535,1));
            return 0;
        }"#;
    assert!(checked_plan(source).contains("peeled narrowing loop entry"));
    let out = compare(source, true, 101).1;
    assert!(out.starts_with(b"65535\n") && out.ends_with(b"9"));
    // The mask bounds n*31 but the addition can still overflow later.
    let later = source
        .replace("n*31+3", "n*31+65000")
        .replace("step(1,8)", "step(0,8)");
    assert!(checked_plan(&later).contains("peeled narrowing loop entry"));
    assert_eq!(compare(&later, true, 101).1, b"65535\n9");
}

#[test]
fn deep_relay_is_independent_of_global_provenance_rounds() {
    use std::fmt::Write;
    let mut source = String::from("fn add(v:Array<u64>):u64 { var n:u64=3;var i:usize=0;while i<v.len(){n+=v.at(i);i+=1;}return n;}\n");
    let mut callee = "add".to_string();
    for i in 0..600 {
        writeln!(
            source,
            "fn hop{i}(v:Array<u64>):u64 {{return {callee}(v);}}"
        )
        .unwrap();
        callee = format!("hop{i}");
    }
    writeln!(
        source,
        "fn main():i32 {{ var a:Array<u64>=[];a.push(9);println({callee}(a));return 0;}}"
    )
    .unwrap();
    assert!(checked_plan(&source).contains("streaming reduction"));
    assert_eq!(compare(&source, true, 0).1, b"12\n");
}

#[test]
fn checked_loop_hints_preserve_tails_and_fault_sites() {
    // Neither loop uses an array or a reduction helper. The odd bounds force
    // LLVM to handle a remainder when it accepts the advisory metadata.
    let src = r#"
        fn mix(start:u32):u32 {
            var n=start;
            var i:u32=0;
            while i<131 {n=(n*17+i)&1023;i+=1;}
            return n;
        }
        fn shift(start:u16):u16 {
            var x:u16=0;
            var j:u16=0;
            while j<99 {x=x^((start+j)%13);j+=1;}
            return x;
        }
        fn main():i32 {println(mix(23));println(shift(65437));return 0;}"#;
    let (ir, _) = compare(src, true, 0);
    if cfg!(target_arch = "aarch64") {
        assert_eq!(ir.matches(", !llvm.loop !").count(), 2);
        for count in [4, 8] {
            assert!(ir.contains(&format!("!\"llvm.loop.unroll.count\", i32 {count}")));
        }
    }
    let late = src.replace("65437", "65438");
    assert_eq!(
        compare(&late, true, 101)
            .1
            .iter()
            .filter(|&&c| c == b'\n')
            .count(),
        1
    );
    let short = src.replace("131", "13").replace("99", "9");
    assert!(!checked_plan(&short).contains("checked loop unroll"));
    let project = Project::new(src);
    for mode in ["off", "analyze"] {
        let ir = invoke(&project, mode, "emit-llvm", true);
        assert!(ir.status.success());
        assert!(!String::from_utf8_lossy(&ir.stdout).contains("llvm.loop.unroll"));
    }
}

#[test]
fn deep_borrowed_result_keeps_its_origin_and_rejects_an_escape() {
    use std::fmt::Write;
    let mut source = String::from(
        "class Item {pub value:i32;new(v:i32){value=v;}}\nfn origin(v:Item):Item {return v;}\n",
    );
    let mut target = "origin".to_string();
    for i in 0..600 {
        writeln!(source, "fn relay{i}(v:Item):Item {{return {target}(v);}}").unwrap();
        target = format!("relay{i}");
    }
    let valid = format!(
        "{source}fn main():i32 {{let a=Item.new(7);let b={target}(a);println(a.value+b.value);return 0;}}"
    );
    assert_eq!(compare(&valid, true, 0).1, b"14\n");
    let invalid = format!(
        "{source}fn escaping():Item {{let a=Item.new(5);return {target}(a);}}
        fn main():i32 {{let x=escaping();println(x.value);return 0;}}"
    );
    let project = Project::new(&invalid);
    for mode in ["off", "optimize"] {
        let out = invoke(&project, mode, "emit-llvm", true);
        let message = String::from_utf8_lossy(&out.stderr);
        assert!(!out.status.success() && out.stdout.is_empty());
        assert!(
            message.contains("E0395") && message.contains("owner ends its lifetime"),
            "{message}"
        );
    }
}

#[test]
fn graph_walk_follows_returned_alias_and_replaces_shared_edges() {
    let source = include_str!("../../../performance/puro-graph/graph.cl")
        .replace(
            "unsafe* { start = (getchar() as u8) as usize; }",
            "start = 5;",
        )
        .replace("262147", "37")
        .replace("1048576", "256");
    let trace = checked_plan(&source);
    assert!(trace.contains("lookup parameter 0: field effects {(Return, [])}"));
    assert!(trace.contains("score parameter 0: field effects {(Read, [2])}"));
    assert!(trace.contains("follow parameter 0: field effects {(Read, [1]), (Read, [5])}"));
    assert!(trace.contains("field mask 0x26, stride 24 bytes, 1 readonly row snapshots"));
    assert!(trace.contains("reserve exactly 37 elements"));
    assert!(trace.contains("direct packed reader m0::follow"));
    let (ir, out) = compare(&source, true, 0);
    assert!(ir.contains(".subset26"));
    let (mut index, mut total) = (5usize, 0);
    for i in 0..256 {
        let v = if index == 5 { 257 } else { index };
        total += v * 7 + 11;
        index = if i % 4 == 0 {
            (v / 2 * 22695477 + 1) % 37
        } else {
            (v * 1664525 + 1013904223) % 37
        };
    }
    assert_eq!(out, format!("{total}\n{index}\n").as_bytes());
    for bad in [
        source.replace("graph.at(index)", "graph.at(37)"),
        source.replace("graph.set(start", "graph.set(37"),
    ] {
        assert!(compare(&bad, true, 101).0.contains(".subset26"));
    }
}

const RING: &str = r#"
class Data {pub cost:u64;pub tag:u64;new(c:u64){cost=c;tag=c+3;}}
class Node {
    pub next:usize;
    pub data:Data;
    pub parent:usize;
    new(i:usize,c:u64){next=i;data=Data.new(c);parent=0;}
    pub link(self):usize {return next;}
}
fn weight(n:Node):u64 {return n.data.cost+2;}
fn relay(n:Node,k:usize):u64 {if k==0 {return weight(n);}return relay(n,k-1);}
fn main():i32 {
    var nodes:Array<Node> = [];
    var i:usize=0;
    while i<10 {nodes.push(Node.new((i+1)%10,i as u64));i+=1;}
    var total:u64=0;
    var j:usize=0;
    i=0;
    while i<20 {let n=nodes.at(j);total+=relay(n,2);j=n.link();i+=1;}
    println(total);
    return 0;
}
"#;

#[test]
fn recursive_field_paths_keep_nested_payload_and_pin_identity() {
    let trace = checked_plan(RING);
    assert!(trace.contains("relay parameter 0: field effects {(Read, [1, 0])}"));
    assert!(trace.contains("field mask 0x3, stride 16 bytes"));
    assert_eq!(compare(RING, true, 0).1, b"130\n");
    let nested = RING.replace(
        "fn weight(n:Node):u64 {return n.data.cost+2;}",
        "fn sub(n:Node):Data {return n.data;} fn weight(n:Node):u64 {return sub(n).cost+2;}",
    );
    let trace = checked_plan(&nested);
    assert!(trace.contains("sub parameter 0: field effects {(Return, [1])}"));
    assert!(trace.contains("field mask 0x3, stride 16 bytes"));
    assert_eq!(compare(&nested, true, 0).1, b"130\n");
    let identity = RING.replace(
        "return n.data.cost+2;",
        "if same_identity(n,n) {return n.data.cost+2;}return 0;",
    );
    let trace = checked_plan(&identity);
    assert!(trace.contains("(Identity, [])"));
    assert!(!trace.contains("field mask"));
    assert_eq!(compare(&identity, true, 0).1, b"130\n");
}

#[test]
fn closed_mutable_loans_scatter_only_the_verified_writes() {
    let source = RING
        .replace(
            "fn main()",
            "fn update(var n:Node) {n.data.cost+=1;} fn edit(var n:Node) {update(n);} fn main()",
        )
        .replace(
            "var total",
            "var first=nodes.at_mut(1);edit(first);var total",
        );
    let trace = checked_plan(&source);
    assert!(trace.contains("edit parameter 0: field effects {(Read, [1, 0]), (Write, [1, 0])}"));
    assert!(trace.contains("field mask 0x3, stride 16 bytes"));
    assert!(trace.contains("write back field mask 0x2"));
    assert_eq!(compare(&source, true, 0).1, b"132\n");
    let fault = source.replace("cost+=1;", "cost+=1;assert(false);");
    assert!(checked_plan(&fault).contains("write back field mask 0x2"));
    compare(&fault, true, 101);
    let multiple = source.replace("edit(first);", "edit(first);edit(first);");
    assert_eq!(
        checked_plan(&multiple)
            .matches("write back field mask 0x2")
            .count(),
        2
    );
    assert_eq!(compare(&multiple, true, 0).1, b"134\n");
    let excessive = source.replace("edit(first);", &"edit(first);".repeat(9));
    assert!(!checked_plan(&excessive).contains("write back field mask"));
    assert_eq!(compare(&excessive, true, 0).1, b"148\n");
}

#[test]
fn mixed_width_nested_rows_preserve_updates_bounds_and_unused_effects() {
    let source = r#"
    fn observe(i:usize):u64 {if i==36 {print(7);} return i as u64;}
    fn main():i32 {
        var a:Array<((u8,u64),(u16,u32))>=[];
        var i:usize=0;
        while i<37 {a.push(((i as u8,observe(i)),(4,i as u32)));i+=1;}
        a.set(6,((1,2),(3,4)));
        println((a.at(6).0).0);
        println((a.at(29).1).1);
        return 0;
    }"#;
    assert!(
        checked_plan(source).contains("field mask 0x9, stride 5 bytes, 0 readonly row snapshots")
    );
    let (ir, out) = compare(source, true, 0);
    assert!(ir.contains(".subset9"));
    assert_eq!(out, b"71\n29\n");
    for bad in [
        source.replace("a.at(6)", "a.at(37)"),
        source.replace("a.set(6", "a.set(37"),
    ] {
        let (ir, out) = compare(&bad, true, 101);
        assert!(ir.contains(".subset9"));
        assert_eq!(out, b"7");
    }
}

#[test]
fn projected_by_value_tuple_keeps_logical_call_abi() {
    let source = r#"
    fn cost(t:(u32,u32,u32)):u32 {return t.1+3;}
    fn main():i32 {
        var a:Array<(u32,u32,u32)>=[];
        var i:usize=0;
        while i<89 {a.push((i as u32,3,7));i+=1;}
        println(cost(a.at(12)));
        return 0;
    }"#;
    assert!(checked_plan(source).contains("field mask 0x2, stride 4 bytes"));
    let (ir, out) = compare(source, true, 0);
    assert!(ir.contains(".column1"));
    assert_eq!(out, b"6\n");
}

#[test]
fn proved_count_selects_stack_or_exact_growth_and_rejects_ambiguous_loops() {
    let source = r#"
    fn main():i32 {
        var a:Array<u64>=[];
        var i:usize=0;
        while i<89 {a.push(i as u64);i+=1;}
        println(a.at(12));
        return 0;
    }"#;
    let small = source.replace("<89", "<19");
    assert!(checked_plan(&small).contains("bounded stack vector"));
    assert_eq!(compare(&small, true, 0).1, b"12\n");
    assert!(checked_plan(source).contains("reserve exactly 89 elements"));
    assert_eq!(compare(source, true, 0).1, b"12\n");
    for control in [
        source.replace("usize=0", "usize=1"),
        source.replace("i+=1", "i+=2"),
        source.replace("a.push(i as u64);", "if i%2==0 {a.push(i as u64);}"),
        source.replace("println(a.at(12));", "println(a.capacity());"),
        source.replace(
            "a.push(i as u64);",
            "var j:usize=0;while j<2 {a.push(i as u64);j+=1;}",
        ),
    ] {
        let trace = checked_plan(&control);
        assert!(
            !trace.contains("reserve exactly") && !trace.contains("bounded stack vector"),
            "{control}"
        );
        compare(&control, true, 0);
    }
}

#[test]
fn release_after_multiple_copies_requires_source_dead_on_every_exit() {
    let source = include_str!("../../../performance/puro-study/retention.cl");
    let late = source.replace("// LATE_READ", "assert(packet.at(97)==77);");
    let decision = "release copied source before suspension";
    assert!(checked_plan(source).contains(decision));
    assert!(!checked_plan(&late).contains(decision));
    compare(source, true, 0);
    compare(&late, true, 0);
}

#[test]
fn one_reader_can_use_different_packed_offsets_and_the_original_abi() {
    let source = r#"
class Data {
    pub a:u8;
    pub b:u64;
    pub c:u32;
    pub d:u64;
    new(v:u64){a=v as u8; b=v+10; c=(v+7) as u32; d=v+20;}
}
fn read(phase:usize,n:Data):u64 { if phase==0 {return n.b;} return n.d; }
fn main():i32 {
    var x:Array<Data>=[];
    var y:Array<Data>=[];
    var i:usize=0;
    while i<37 {x.push(Data.new(i as u64));y.push(Data.new((i+1) as u64));i+=1;}
    println(x.at(4).a);
    println(read(0,x.at(5)));
    println(read(1,y.at(7)));
    let z=Data.new(100);
    println(read(1,z));
    return 0;
}
"#;
    let trace = checked_plan(source);
    assert_eq!(trace.matches("direct packed reader m0::read").count(), 2);
    assert!(trace.contains("stride 17 bytes") && trace.contains("stride 16 bytes"));
    assert_eq!(compare(source, true, 0).1, b"4\n15\n28\n120\n");
    let fault = source.replace("return n.d;", "return n.d / ((phase - 1) as u64);");
    assert_eq!(compare(&fault, true, 101).1, b"4\n15\n");
}

const ROW_NETWORK: &str = r#"
class Row {
    pub id:usize; pub price:u64; pub paid:u64; pub extra:u64;
    new(i:usize) {id=i;price=(i as u64)*3;paid=price+4;extra=price+23;}
}
fn get(v:Array<Row>,i:usize):u64 {let r=v.at(i);return r.price+r.paid;}
fn edit(var v:Array<Row>,i:usize){v.set(i,Row.new(20));}
fn relay(v:Array<Row>,i:usize):u64 {
    if i==7 {return get(v,i);}
    return relay(v,i+1);
}
fn main():i32 {
    var a:Array<Row>=[];
    var i:usize=0;while i<500 {a.push(Row.new(i));i+=1;}
    edit(a,7);println(relay(a,3));return 0;
}
"#;

#[test]
fn recursive_readers_and_mutating_helpers_share_a_checked_layout() {
    let trace = checked_plan(ROW_NETWORK);
    assert!(trace.contains("3 parameters, stride 16 bytes"), "{trace}");
    assert!(trace.contains("connected field mask 0x6"));
    assert_eq!(compare(ROW_NETWORK, true, 0).1, b"124\n");
    let fault = ROW_NETWORK.replace("edit(a,7)", "edit(a,500)");
    assert!(checked_plan(&fault).contains("connected field mask 0x6"));
    compare(&fault, true, 101);
}

#[test]
fn a_second_root_with_observable_capacity_pins_the_shared_parameter() {
    let source = ROW_NETWORK.replace(
        "edit(a,7);",
        "var b:Array<Row>=[];b.push(Row.new(1));println(get(b,0));println(b.capacity());edit(a,7);",
    );
    assert!(!checked_plan(&source).contains("connected field mask"));
    assert_eq!(compare(&source, true, 0).1, b"10\n4\n124\n");
    let shared = source.replace("println(b.capacity());", "");
    assert!(checked_plan(&shared).contains("2 owners, 3 parameters"));
    assert_eq!(compare(&shared, true, 0).1, b"10\n124\n");
}

const ARENA: &str = r#"
fn main():i32 {
    var a:Array<u64>=[];
    var b:Array<u64>=[];
    var i:usize=0;while i<1024 {a.push(i as u64);i+=1;}
    println(a.at(45));
    var j:usize=0;while j<1024 {b.push((j+567) as u64);j+=1;}
    println(b.at(72));
    return 0;
}
"#;

#[test]
fn arena_reuses_disjoint_intervals_and_keeps_simultaneous_values_distinct() {
    assert!(checked_plan(ARENA).contains("heap arena, 2 owners, 8192 bytes"));
    assert_eq!(compare(ARENA, true, 0).1, b"45\n639\n");
    let overlap = ARENA.replace("return 0;", "println(a.at(45));return 0;");
    assert!(checked_plan(&overlap).contains("2 owners, 16384 bytes"));
    assert_eq!(compare(&overlap, true, 0).1, b"45\n639\n45\n");
    let small = ARENA.replace("1024", "89");
    assert!(checked_plan(&small).contains("stack arena, 2 owners, 712 bytes"));
    assert_eq!(compare(&small, true, 0).1, b"45\n639\n");
    let fault = ARENA.replace("b.at(72)", "b.at(1024)");
    assert!(checked_plan(&fault).contains("heap arena"));
    assert_eq!(compare(&fault, true, 101).1, b"45\n");
}

#[test]
fn stack_identity_obeys_generation_cleanup_and_strong_escape() {
    let cycle = include_str!("../../../examples/clust_weak_backedge/main.cl");
    assert!(checked_plan(cycle).contains("main: identity slot"));
    let (ir, out) = compare(cycle, true, 7);
    assert!(ir.contains("%puro.identity") && !ir.contains("call ptr @calloc"));
    assert_eq!(out, b"1\n2\n");
    let fault = cycle.replace(
        "return parent.read();",
        "assert(false);return parent.read();",
    );
    assert_eq!(compare(&fault, true, 101).1, b"1\n2\n");
    let expired = include_str!("../../../examples/clust_weak/main.cl");
    assert_eq!(checked_plan(expired).matches("identity slot").count(), 2);
    assert_eq!(compare(expired, true, 7).1, b"9\n7\n");
    let escaped = expired
        .replace(
            "fn main()",
            "fn make(): Item {return Item.new(7);}\nfn main()",
        )
        .replace("let item = Item.new(7)", "let item = make()");
    let trace = checked_plan(&escaped);
    assert!(!trace.contains("make: identity slot") && trace.contains("expired: identity slot"));
    let (ir, out) = compare(&escaped, true, 7);
    assert!(ir.contains("call ptr @calloc"));
    assert_eq!(out, b"9\n7\n");
}

#[test]
fn packed_element_updates_work_across_calls_and_preserve_checked_failures() {
    let source = ROW_NETWORK.replace("v.set(i,Row.new(20));", "var r=v.at_mut(i);r.price+=7;");
    let plan = checked_plan(&source);
    assert!(plan.contains("connected field mask 0x6"));
    assert!(plan.contains("write back field mask 0x2"));
    assert_eq!(compare(&source, true, 0).1, b"53\n");
    let overflow = source.replace("price+=7", "price+=18446744073709551615");
    assert!(checked_plan(&overflow).contains("write back field mask"));
    compare(&overflow, true, 101);
    let bounds = source.replace("edit(a,7)", "edit(a,500)");
    compare(&bounds, true, 101);
}

#[test]
fn guarded_updates_preserve_the_first_active_overflow_and_skip_unsafe_terms() {
    let source = r#"
    fn main():i32 {
        var n:u8 = 0;
        var sum:u8 = 250;
        while n < 8 {
            let value=n;
            if n < 3 {sum+=value;}
            n+=1;
        }
        println(sum);
        return 0;
    }"#;
    let hint = "guarded scalar update";
    assert!(checked_plan(source).contains(hint));
    assert_eq!(compare(source, true, 0).1, b"253\n");
    let overflow = source.replace("n < 3", "n < 5");
    assert!(checked_plan(&overflow).contains(hint));
    compare(&overflow, true, 101);
    assert_eq!(compare(&overflow, false, 0).1, b"4\n");
    let product = source
        .replace("250", "2")
        .replace("n < 3", "n > 5")
        .replace("sum+=value", "sum*=value");
    assert!(checked_plan(&product).contains("neutral 1"));
    assert_eq!(compare(&product, true, 0).1, b"84\n");
    let bits = source
        .replace("sum+=value", "sum&=value")
        .replace("n < 3", "n > 5");
    assert!(checked_plan(&bits).contains("neutral -1"));
    assert_eq!(compare(&bits, true, 0).1, b"2\n");
    let divide = source
        .replace("250", "0")
        .replace("n < 3", "n != 0")
        .replace("sum+=value", "sum+=8/value");
    assert!(!checked_plan(&divide).contains(hint));
    assert_eq!(compare(&divide, true, 0).1, b"19\n");
    let effect = source.replace("sum+=value", "print(n);sum+=value");
    assert!(!checked_plan(&effect).contains(hint));
    assert_eq!(compare(&effect, true, 0).1, b"012253\n");
}

#[test]
fn packed_readers_use_the_producer_stride_even_without_streaming() {
    let source = include_str!("../../../performance/puro-study/fold.cl")
        .replace("extern \"C\" fn getchar(): i32;", "")
        .replace("unsafe* { seed = getchar() as u64; }", "seed = 81;")
        .replace("1048576", "4097")
        .replace("return sum(rows);", "let value = sum(rows); return value;");
    let materialized = source.replace("return value;", "return value + 1;");
    assert!(checked_plan(&materialized).contains("connected field mask 0x2"));
    assert!(checked_plan(&source).contains("streaming reduction"));
    for checked in [true, false] {
        let (ir, _) = compare(&materialized, checked, 0);
        assert!(ir.contains(".column1("));
        assert!(!compare(&source, checked, 0).0.contains("call ptr @realloc"));
    }
}

#[test]
fn named_results_preserve_the_first_checked_fault() {
    let relay = CHECKED_RELAY
        .replace("return total(v);", "let x=total(v);let y=x;return y;")
        .replace("u8=5", "u8=6");
    assert!(checked_plan(&relay).contains("deferred checked addition"));
    assert_eq!(compare(&relay, true, 101).1, b"37");
    assert_eq!(compare(&relay, false, 0).1, b"30\n7");
    let changed = relay.replace("return y;", "return y ^ 1;");
    assert!(!checked_plan(&changed).contains("streaming reduction"));
    assert_eq!(compare(&changed, true, 101).1, b"37");
}

#[test]
fn packed_rows_can_use_the_top_bit_without_shifting_by_word_size() {
    for n in [32, 33, 63, 64, 65] {
        let fields = vec!["u64"; n].join(",");
        let values = (0..n)
            .map(|i| format!("x+{i}"))
            .collect::<Vec<_>>()
            .join(",");
        let last = n - 1;
        let source = format!(
            "fn main():i32{{
                var a:Array<({fields})>=[];
                var i:usize=0;
                while i<64 {{ let x=i as u64; a.push(({values})); i+=1; }}
                println(a.at(61).{last}+a.at(13).1);
                return 0;
            }}"
        );
        let plan = checked_plan(&source);
        assert_eq!(plan.contains("compact row vector"), n <= 64, "{plan}");
        if n == 64 {
            assert!(plan.contains("0x8000000000000002"));
        }
        let (_, output) = compare(&source, true, 0);
        assert_eq!(output, format!("{}\n", 75 + last).as_bytes());
    }
}

#[test]
fn late_owner_competes_with_more_than_one_mask_of_alternatives() {
    let mut source = String::new();
    let mut calls = String::new();
    for i in 0..70 {
        source.push_str(&format!(
            "fn helper{i}(x:u64):u64 {{
                var a:Array<u64>=[]; var j:usize=0;
                while j<6 {{ a.push(x); j+=1; }}
                return a.at(1)+0;
            }}\n"
        ));
        calls.push_str(&format!("x=helper{i}(x);\n"));
    }
    source.push_str(&format!(
        "fn main():i32 {{
            var x:u64=3;
            {calls}
            var data:Array<u64>=[]; var j:usize=0;
            while j<300001 {{ data.push(x); j+=1; }}
            println(data.at(300000)+0); return 0;
        }}"
    ));
    let plan = checked_plan(&source);
    assert!(plan.contains("reserve exactly 300001 elements"));
    assert_eq!(compare(&source, true, 0).1, b"3\n");
}

#[test]
fn last_copy_proof_counts_observers_after_many_appends() {
    let append = "appendRange(field, original, 97, length);";
    let source = include_str!("../../../performance/logquery/retention.cl")
        .replace("extern \"C\" fn snapshot(): i32;", "")
        .replace("extern \"C\" fn getchar(): i32;", "")
        .replace("unsafe* { snapshot(); }", "")
        .replace("unsafe* { control = getchar(); }", "control=4;")
        .replace(append, &append.repeat(16))
        .replace("field.len() == length", "field.len() == length * 16");
    for (observer, release) in [("", true), ("assert(original.at(97)==77);", false)] {
        let code = source.replace("// SECOND_USE", observer);
        assert_eq!(
            checked_plan(&code).contains("release copied source"),
            release
        );
        compare(&code, true, 0);
    }
}

#[test]
fn shared_record_is_packed_only_when_the_whole_snapshot_fits() {
    for (ty, zero, compact) in [("i32", "0", true), ("u64", "0u64", false)] {
        let source = format!(
            "fn update(stats:shared {{a:{ty},b:{ty}}}):async i32 {{
                var i=0;
                while i<4096 {{
                    stats.edit(s=>{{s.a+=1;s.b+=2;}});
                    if i%64==0 {{ assert(stats.read(s=>s.b==s.a*2)); yieldNow(); }}
                    i+=1;
                }}
                return 0;
            }}
            fn main():async i32 {{
                let stats=shared {{a:{zero},b:{zero}}};
                let x=spawn(update(stats)); let y=spawn(update(stats));
                x.join(); y.join();
                assert(stats.read(s=>s.a)==8192);
                println(stats.read(s=>s.b)); return 0;
            }}"
        );
        assert_eq!(checked_plan(&source).contains("one atomic word"), compact);
        assert_eq!(compare(&source, true, 0).1, b"16384\n");
    }
}

#[test]
fn shared_snapshot_preserves_signed_bits_between_boolean_fields() {
    let source = r#"
fn update(v:shared {a:bool,b:i32,c:bool}):async i32 {
    assert(v.read(s=>s.a));
    assert(v.read(s=>s.b)==2147483647);
    assert(!v.read(s=>s.c));
    v.edit(s=>{s.a=false;s.b=-7;s.c=true;});
    return 0;
}
fn main():async i32 {
    let v=shared {a:true,b:2147483647,c:false};
    let child=spawn(update(v));
    child.join();
    assert(!v.read(s=>s.a));
    assert(v.read(s=>s.b)==-7);
    assert(v.read(s=>s.c));
    return 0;
}
"#;
    assert!(checked_plan(source).contains("one atomic word"));
    compare(source, true, 0);
    compare(source, false, 0);
}

#[test]
fn thirteen_disjoint_vectors_can_reuse_one_arena_slot() {
    let mut source = String::from("fn main():i32 {\n");
    for i in 0..13 {
        source.push_str(&format!("var a{i}:Array<u64>=[];\n"));
    }
    source.push_str("var i:usize=0;\n");
    for n in 0..13 {
        source.push_str(&format!(
            "i=0; while i<1024 {{ a{n}.push((i+{n}) as u64);i+=1; }} println(a{n}.at(0));\n"
        ));
    }
    source.push_str("return 0; }");
    let expected = (0..13).map(|k| format!("{k}\n")).collect::<String>();
    assert!(checked_plan(&source).contains("heap arena, 13 owners, 8192 bytes"));
    assert_eq!(compare(&source, true, 0).1, expected.as_bytes());
    let live = source.replace("return 0;", "println(a0.at(900)); return 0;");
    assert!(checked_plan(&live).contains("heap arena, 13 owners, 16384 bytes"));
    assert_eq!(compare(&live, true, 0).1, (expected + "900\n").as_bytes());
}

const INDIRECT_FIELDS: &str = r#"
class Row {
    pub a:u64;pub b:u64;pub c:u64;pub d:u64;
    new(x:u64){a=x;b=x+1;c=x+2;d=x+3;}
}
fn left(r:Row):u64 {return r.b+0;}
fn right(r:Row):u64 {return r.d+0;}
fn apply(op:(Row)=>u64,r:Row):u64 {return op(r);}
fn main():i32 {
    var rows:Array<Row> = [];
    var i:usize=0;
    while i<64 {rows.push(Row.new(i as u64));i+=1;}
    i=0;
    var total:u64=0;
    while i<64 {
        let op:(Row)=>u64=if i%2==0 {left} else {right};
        total+=apply(op,rows.at(i));
        i+=1;
    }
    println(total);
    return 0;
}
"#;

#[test]
fn indirect_summary_unions_targets_and_preserves_identity() {
    let plan = checked_plan(INDIRECT_FIELDS);
    assert!(plan.contains("field mask 0xa, stride 16 bytes"), "{plan}");
    assert!(plan.contains("parameter 1: field effects {(Read, [1]), (Read, [3])}"));
    assert_eq!(compare(INDIRECT_FIELDS, true, 0).1, b"2144\n");
    let identity = INDIRECT_FIELDS.replace(
        "return r.d+0;",
        "if same_identity(r,r) {return r.d+0;} return 0;",
    );
    let plan = checked_plan(&identity);
    assert!(plan.contains("(Identity, [])"));
    assert!(!plan.contains("field mask"));
    assert_eq!(compare(&identity, true, 0).1, b"2144\n");
}

#[test]
fn projected_local_fold_requires_a_safe_prefix_or_wrapping_arithmetic() {
    let code = r#"
fn main():i32 {
    var data:Array<(u64,u64,u64,u64)> = [];
    var i:usize=0;
    while i<64 {
        let x=i as u64;
        data.push((x,x+1,x*17+2,x+3));
        i+=1;
    }
    var acc:u64=19;
    var k:usize=0;
    while k<data.len() {acc=acc+data.at(k).2;k+=1;}
    println(acc);
    return 0;
}
"#;
    assert!(checked_plan(code).contains("streaming reduction"));
    assert_eq!(compare(code, true, 0).1, b"34419\n");
    let filter = code
        .replace(
            "data.push((x,x+1,x*17+2,x+3));",
            "if i%7<4 {data.push((x,x+1,x*17+2,x+3));}",
        )
        .replace("acc+data", "acc^data");
    assert!(checked_plan(&filter).contains("streaming reduction"));
    assert!(!compare(&filter, true, 0).0.contains("call ptr @realloc"));
    let bad = code
        .replace("=19;", "=18446744073709551614;")
        .replace("var acc", "print(7);var acc");
    assert!(!checked_plan(&bad).contains("streaming reduction"));
    assert_eq!(compare(&bad, true, 101).1, b"7");
    assert_eq!(compare(&bad, false, 0).1, b"734398\n");
    let retained = code.replace("println(acc);", "println(data.at(1).0);println(acc);");
    assert!(!checked_plan(&retained).contains("streaming reduction"));
    assert_eq!(compare(&retained, true, 0).1, b"1\n34419\n");
}

#[test]
fn branch_writes_commit_on_each_path_without_releasing_the_row_early() {
    let code = INDIRECT_FIELDS
        .replace(
            "fn main()",
            "fn bump(var r:Row){r.b+=3;} fn add(var r:Row){r.d+=r.b;} fn main()",
        )
        .replace(
            "let op:(Row)=>u64=if i%2==0 {left} else {right};",
            "var r=rows.at_mut(i); if i%2==0 {bump(r);} else {add(r);}",
        )
        .replace(
            "total+=apply(op,rows.at(i));",
            "total+=rows.at(i).b+rows.at(i).d;",
        );
    let plan = checked_plan(&code);
    assert!(plan.contains("write back field mask 0x2"));
    assert!(plan.contains("write back field mask 0x8"));
    assert_eq!(compare(&code, true, 0).1, b"5440\n");
    let fail = code.replace("r.d+=r.b;", "r.d+=r.b;print(8);assert(false);");
    assert_eq!(compare(&fail, true, 101).1, b"8");
}

#[test]
fn embedded_scalar_frames_use_aligned_bytes_and_preserve_the_word_limit() {
    for (n, bytes) in [(56, 504), (57, 512), (58, 0)] {
        let code = format!(
            "fn child(x:i32):async i32 {{var v=x;{} yieldNow();return v;}}
            fn main():async i32 {{println(child(1));return 0;}}",
            "v+=1;".repeat(n)
        );
        let plan = checked_plan(&code);
        if bytes != 0 {
            assert!(
                plan.contains(&format!("shared child slot <= {bytes} bytes")),
                "{plan}"
            );
        }
        let (ir, output) = compare(&code, true, 0);
        assert_eq!(ir.contains("%child.slot ="), bytes != 0);
        assert_eq!(output, format!("{}\n", n + 1).as_bytes());
    }
}
