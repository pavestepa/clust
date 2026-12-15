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
