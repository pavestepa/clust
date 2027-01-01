use super::*;

fn emit(p: &Project, stage: &str, mode: &str) -> Output {
    Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&p.0)
        .env("CLUST_SEMANTIC", stage)
        .env("CLUST_PURO", mode)
        .env("CLUST_PURO_EXPLAIN", "1")
        .env_remove("CLUST_PURO_TRIALS")
        .args(["emit-llvm", "main.cl", "--release", "--overflow-checks=on"])
        .output()
        .unwrap()
}

#[test]
fn summary_tracks_normal_cycles_without_changing_ir() {
    let p = Project::new(
        "fn main():i32 { var a:i32 = 0; while a < 4 { if a == 2 { a += 1; } a += 1; } return a; }",
    );
    let base = emit(&p, "off", "optimize");
    let summary = emit(&p, "s0", "optimize");
    assert!(base.status.success() && summary.status.success());
    assert_eq!(base.stdout, summary.stdout);
    let explanation = String::from_utf8_lossy(&summary.stderr);
    assert!(
        explanation.contains("SEM S0 main result=i32 cycles=1 branches=2"),
        "{explanation}"
    );
    assert!(!String::from_utf8_lossy(&emit(&p, "s0", "off").stderr).contains("SEM S0"));
    assert!(!emit(&p, "invalid", "optimize").status.success());
}

#[test]
fn planning_cannot_erase_a_source_error() {
    let p = Project::new("fn main():i32 { let n = 1; n += 1; return 0; }");
    let base = emit(&p, "off", "optimize");
    let attempt = emit(&p, "s0", "optimize");
    assert!(!base.status.success());
    assert_eq!(base.status, attempt.status);
    assert_eq!(base.stderr, attempt.stderr);
}

fn plan(p: &Project, stage: &str) -> String {
    let output = emit(p, stage, "optimize");
    let log = String::from_utf8(output.stderr).unwrap();
    assert!(
        output.status.success() && !log.contains("emission fallback"),
        "{log}"
    );
    log
}

fn kernel(name: &str) -> String {
    let source = include_str!("../../../performance/universality/kernels.cl");
    let start = source
        .find(&format!("pub extern \"C\" fn {name}("))
        .unwrap();
    let end = source[start..].find("\n}").unwrap();
    format!(
        "use core.bytes.append_range;\n{}",
        &source[start..start + end + 2]
    )
}

#[test]
fn recurrence_uses_operands_and_declines_different_programs() {
    let source = kernel("world").replace("world(", "motion(");
    let sample = source.replace("tick < 32", "tick < 7");
    let p = Project::new(&sample);
    let explanation = plan(&p, "s1");
    assert!(
        explanation.contains("independent byte recurrence ticks=7"),
        "{explanation}"
    );
    assert!(!plan(&p, "s0").contains("SEM S1"));
    assert_eq!(
        emit(&p, "s1", "analyze").stdout,
        emit(&p, "off", "analyze").stdout
    );
    for changed in [
        source.replace("& 255", "& 127"),
        source.replace("tick < 32", "tick < 256"),
        source.replace("n + i", "i + 1"),
        source.replace("tick += 1;", "assert(x.at(0) == 1); tick += 1;"),
        source.replace("j + 1", "j + 2"),
        source.replace("i += 1;", "i += 2;"),
    ] {
        let q = Project::new(&changed);
        assert!(!plan(&q, "s1").contains("SEM S1"), "{changed}");
        assert_eq!(
            emit(&q, "s1", "optimize").stdout,
            emit(&q, "off", "optimize").stdout
        );
    }
}

fn record_source() -> String {
    let kernels = include_str!("../../../performance/universality/kernels.cl");
    let log = include_str!("../../../performance/logquery/main.cl");
    let a = log.find("fn locate(").unwrap();
    let b = log.find("// A value above").unwrap();
    let c = kernels.find("fn log_match(").unwrap();
    let d = kernels.find("// Packed component").unwrap();
    format!(
        "use core.bytes.{{append_range,match_text}};\n{}\n{}",
        &log[a..b],
        &kernels[c..d]
    )
}

#[test]
fn record_plan_checks_the_literal_delimiter_and_both_helpers() {
    let source = record_source()
        .replace("ERROR", "ECHO")
        .replace("contains_error", "has_word");
    let p = Project::new(&source);
    let explanation = plan(&p, "s2");
    assert!(
        explanation.contains("count matching records delimiter=10 token-bytes=4"),
        "{explanation}"
    );
    assert!(!plan(&p, "s1").contains("SEM S2"));
    for changed in [
        source.replace("ECHO", "EXIT\\n"),
        source.replace("ECHO", "INFO"),
        source.replace("i + 1, 69", "i + 2, 69"),
        source.replace("count += 1", "count += 2"),
        source.replace(
            "return has_word(row);",
            "assert(n < 5); return has_word(row);",
        ),
    ] {
        let q = Project::new(&changed);
        assert!(!plan(&q, "s2").contains("SEM S2"), "{changed}");
    }
}

#[test]
#[cfg(target_arch = "aarch64")]
fn vector_suffix_keeps_the_short_input_and_checked_paths() {
    let source = r#"
        fn fold(data:Array<u8>):u64 {
            var total:u64=0;
            var i:usize=0;
            while i<data.len() { total+=data.at(i) as u64; i+=1; }
            return total;
        }
        fn main():i32 {
            var values:Array<u8>=[];
            var i:usize=0;
            while i<=130 {
                assert(fold(values)==(i as u64)*255);
                values.push(255);
                i+=1;
            }
            return 0;
        }"#;
    let p = Project::new(source);
    let ir = emit(&p, "s3", "optimize");
    let text = String::from_utf8_lossy(&ir.stdout);
    assert!(text.contains("%v.masked") && text.contains("%sum.bound"));
    assert!(!plan(&p, "s2").contains("SEM S3"));
    let run = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&p.0)
        .env("CLUST_SEMANTIC", "s3")
        .args(["run", "main.cl", "--release"])
        .output()
        .unwrap();
    assert!(
        run.status.success(),
        "{}",
        String::from_utf8_lossy(&run.stderr)
    );
}

fn table_source() -> String {
    kernel("kv").replace(
        "use core.bytes.append_range;",
        "use core.bytes.append_zeros;",
    )
}

#[test]
fn dense_table_requires_closed_updates_and_a_proven_domain() {
    let source = table_source();
    let p = Project::new(&source);
    assert!(plan(&p, "s4").contains("dense byte table"));
    assert!(!plan(&p, "s3").contains("SEM S4"));
    for changed in [
        source.replace("& 15", "& 31"),
        source.replace("4096", "4095"),
        source.replace("i += 4;", "rows.push(0); i += 4;"),
        source.replace(
            "append_zeros(rows, 4096);",
            "if data.len() > 0 { append_zeros(rows, 4096); }",
        ),
    ] {
        let q = Project::new(&changed);
        assert!(!plan(&q, "s4").contains("SEM S4"), "{changed}");
    }
}

#[test]
fn incremental_plan_requires_the_complete_observer_and_known_writers() {
    let source = include_str!("../../../performance/universality/incremental.cl");
    let p = Project::new(&source.replace("sum_rows", "inspect"));
    assert!(plan(&p, "s5").contains("incremental sum"));
    assert!(!plan(&p, "s4").contains("SEM S5"));
    for changed in [
        source.replace("0;\n    var i:", "1;\n    var i:"),
        source.replace("i += 1;", "i += 2;"),
        source.replace("return total;", "assert(total < 5000); return total;"),
        source.replace("i += 3;", "rows.push(0); i += 3;"),
        source.replace("& 15", "& 127"),
    ] {
        let q = Project::new(&changed);
        assert!(!plan(&q, "s5").contains("SEM S5"), "{changed}");
    }
}

#[test]
fn schedule_selection_keeps_a_portable_equivalent_for_changed_ticks() {
    let source = kernel("world").replace("tick < 32", "tick < 7");
    let p = Project::new(&source);
    let result = emit(&p, "s6", "optimize");
    let explain = String::from_utf8_lossy(&result.stderr);
    assert!(
        result.status.success() && explain.contains("SEM S6 weighted fold"),
        "{explain}"
    );
    let portable = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&p.0)
        .env("CLUST_SEMANTIC", "s6")
        .env("CLUST_SEMANTIC_PORTABLE", "1")
        .env("CLUST_PURO", "optimize")
        .env("CLUST_PURO_EXPLAIN", "1")
        .env_remove("CLUST_PURO_TRIALS")
        .args(["emit-llvm", "main.cl", "--release", "--overflow-checks=on"])
        .output()
        .unwrap();
    assert!(portable.status.success());
    assert!(String::from_utf8_lossy(&portable.stderr).contains("selected=portable16"));
    assert_eq!(portable.stdout, emit(&p, "s1", "optimize").stdout);
    if explain.contains("selected=udot256") {
        assert!(String::from_utf8_lossy(&result.stdout).contains("llvm.aarch64.neon.udot"));
    } else {
        assert_eq!(portable.stdout, result.stdout);
    }
    let invalid = Project::new(&source.replace("j + 1", "j + 3"));
    assert!(!plan(&invalid, "s6").contains("SEM S6 weighted fold"));
}

#[test]
fn provisional_summaries_do_not_bypass_coli_or_change_s6() {
    let source = kernel("world");
    let p = Project::new(&source);
    let explanation = plan(&p, "u0");
    assert!(explanation.contains("SEM U0 provisional before COLI"));
    assert!(explanation.contains("SEM S1"));
    assert_eq!(
        emit(&p, "u0", "optimize").stdout,
        emit(&p, "s6", "optimize").stdout
    );
    assert_eq!(
        emit(&p, "u0", "analyze").stdout,
        emit(&p, "off", "off").stdout
    );
    assert!(!String::from_utf8_lossy(&emit(&p, "u0", "off").stderr).contains("SEM U"));
    let bad = Project::new(
        "use core.vec.Vec; class Item {pub value:i32; new(n:i32){self.value=n;}}
        fn main():i32 {var a=Vec<Item>.new(); a.push(Item.new(7)); let x=a.at(0);
        a.push(Item.new(9)); return x.value;}",
    );
    let baseline = emit(&bad, "off", "optimize");
    assert!(String::from_utf8_lossy(&baseline.stderr).contains("E0381"));
    for stage in [
        "u0", "u1", "u2", "u3", "v0", "v1", "v2", "v3", "a0", "a1", "a2", "a3",
    ] {
        let rejected = emit(&bad, stage, "optimize");
        assert_eq!(rejected.status, baseline.status);
        assert!(rejected.stdout.is_empty());
        assert_eq!(rejected.stderr, baseline.stderr);
    }
}

fn observation_source() -> &'static str {
    r#"pub extern "C" fn measure(input: Array<u8>): u64 {
        let count = input.len();
        var cursor: usize = 0;
        var result: u64 = 0;
        while count > cursor {
            let amount = input.at(cursor) as u64;
            result = amount + result;
            cursor = 1 + cursor;
        }
        return result;
    }"#
}

#[test]
fn infer_reduction_through_temporaries_and_reordered_operands() {
    let source = observation_source();
    for variant in [
        source.to_owned(),
        source
            .replace("count > cursor", "cursor < count")
            .replace("result = amount + result", "result += amount")
            .replace("cursor = 1 + cursor", "cursor += 1"),
    ] {
        let p = Project::new(&variant);
        assert!(plan(&p, "u1").contains("proved byte sum by induction"));
        assert!(!plan(&p, "u0").contains("SEM U1"));
    }
    for variant in [
        source.replace("1 + cursor", "2 + cursor"),
        source.replace("amount + result", "amount + amount"),
        source.replace("cursor) as", "cursor + 1) as"),
        source.replace("count > cursor", "count >= cursor"),
        source.replace("cursor = 1", "assert(amount < 9); cursor = 1"),
        source.replace("return result;", "return result + 1;"),
        source.replace("result: u64 = 0", "result: u64 = 1"),
    ] {
        let p = Project::new(&variant);
        assert!(!plan(&p, "u1").contains("SEM U1"), "{variant}");
        assert_eq!(
            emit(&p, "u0", "optimize").stdout,
            emit(&p, "u1", "optimize").stdout
        );
    }
}

#[test]
fn infer_recurrence_from_two_independent_loop_transitions() {
    let source = include_str!("../../../performance/universality/equivalent.cl");
    let start = source.find("pub extern \"C\" fn world(").unwrap();
    let source = format!("use core.bytes.append_range;\n{}", &source[start..]);
    let p = Project::new(&source);
    assert!(!plan(&p, "u1").contains("SEM S1"));
    assert!(plan(&p, "u2").contains("SEM U2"));
    for variant in [
        source.replace("& 255", "& 127"),
        source.replace("i + n", "i + 1"),
        source.replace("n > i", "n >= i"),
        source.replace("x.set(i, value);", "x.set(i, value); x.set(i, value);"),
        source.replace("i = i + 1", "tick += 1; i = i + 1"),
        source.replace("i = i + 1", "assert(value != 3); i = i + 1"),
        source.replace("j = 1 + j", "j = 2 + j"),
        source.replace("item * weight", "item + weight"),
    ] {
        let q = Project::new(&variant);
        assert!(!plan(&q, "u2").contains("SEM S1"), "{variant}");
        assert_eq!(
            emit(&q, "u2", "optimize").stdout,
            emit(&q, "u1", "optimize").stdout
        );
    }
}

#[test]
fn forward_only_exact_bounded_predicates() {
    let source = record_source().replace("return contains_error(row);", "return matches(row);");
    let source = format!(
        "{source}
        fn matches(a:Array<u8>):bool {{ return classify(a); }}
        fn classify(a:Array<u8>):bool {{ return contains_error(a); }}"
    );
    let p = Project::new(&source);
    assert!(!plan(&p, "u2").contains("SEM S2"));
    assert!(plan(&p, "u3").contains("SEM U3"));
    let four = source.replace("return classify(a);", "return first(a);")
        + " fn first(a:Array<u8>):bool { return second(a); }
          fn second(a:Array<u8>):bool { return classify(a); }";
    assert!(plan(&Project::new(&four), "u3").contains("SEM U3"));
    for variant in [
        source.replace(
            "return classify(a);",
            "assert(a.len() < 5); return classify(a);",
        ),
        source.replace("return contains_error(a);", "return !contains_error(a);"),
        source.replace("return contains_error(a);", "return matches(a);"),
        source.replace("ERROR", "INFO"),
        four.replace("return second(a);", "return third(a);")
            + " fn third(a:Array<u8>):bool { return second(a); }",
    ] {
        let q = Project::new(&variant);
        assert!(!plan(&q, "u3").contains("SEM S2"), "{variant}");
        assert_eq!(
            emit(&q, "u3", "optimize").stdout,
            emit(&q, "u2", "optimize").stdout
        );
    }
}

#[test]
fn compose_sum_contract_for_repeated_observations() {
    let fixture = include_str!("../../../performance/universality/incremental.cl");
    let source = fixture.replace(
        &fixture[fixture.find("fn sum_rows(").unwrap()..fixture.find("pub extern").unwrap()],
        &format!(
            "{}\nfn sum_rows(a:Array<u8>):u64 {{return inspect(a);}}
            fn inspect(a:Array<u8>):u64 {{return measure(a);}}\n",
            observation_source().replace("pub extern \"C\" ", "")
        ),
    );
    let p = Project::new(&source);
    assert!(!plan(&p, "u2").contains("SEM S5"));
    assert!(plan(&p, "u3").contains("SEM S5"));
    for variant in [
        source.replace("return measure(a);", "return measure(a) + 1;"),
        source.replace(
            "return inspect(a);",
            "assert(a.len() < 9); return inspect(a);",
        ),
        source.replace("1 + cursor", "2 + cursor"),
        source.replace("result = amount + result", "result = amount + amount"),
        source.replace("i += 3;", "rows.push(0); i += 3;"),
    ] {
        let q = Project::new(&variant);
        assert!(!plan(&q, "u3").contains("SEM S5"), "{variant}");
    }
}

const OBSERVATIONS: &str = include_str!("../../../performance/universality/observations.cl");

#[test]
fn typed_access_requires_the_same_live_index_and_owner() {
    let source = r#"fn probe(data:Array<i64>, extra:Array<i64>):i64 {
        var i:usize=0;
        var result:i64=0;
        while i<data.len() {
            result += data.at(i) + 0;
            i+=1;
        }
        return result;
    }
    fn main():i32 {
        var a:Array<i64>=[-7,1,2];
        var b:Array<i64>=[10];
        assert(probe(a,b)==-4);
        return 0;
    }"#;
    let p = Project::new(source);
    assert!(plan(&p, "v0").contains("element=i64"));
    assert!(!plan(&p, "u3").contains("SEM V"));
    assert_eq!(
        emit(&p, "v3", "analyze").stdout,
        emit(&p, "off", "off").stdout
    );
    for changed in [
        source.replace("data.at(i)", "extra.at(i)"),
        source.replace("result +=", "i += 1; result +="),
        source.replace("i<data", "i<=data"),
        source.replace("data.at(i)", "data.at(i+1)"),
        source.replace("data.at(i)", "data.at(i-1)"),
    ] {
        let q = Project::new(&changed);
        assert!(!plan(&q, "v3").contains("SEM V"), "{changed}");
        assert_eq!(
            emit(&q, "v3", "optimize").stdout,
            emit(&q, "u3", "optimize").stdout
        );
    }
}

#[test]
fn descriptor_paths_distinguish_nested_siblings() {
    let p = Project::new(OBSERVATIONS);
    let initial = plan(&p, "v0");
    assert!(initial.contains("SEM V0 m0::amounts"));
    assert!(initial.contains("element=i32") && initial.contains("element=u16"));
    assert!(!initial.contains("SEM V0 m0::keys"));
    assert!(plan(&p, "v1").contains("SEM V1 m0::keys matched field path depth=2"));
    let sibling = OBSERVATIONS.replace("store.active.rows.at(i)", "store.active.other.at(i)");
    assert!(!plan(&Project::new(&sibling), "v3").contains("SEM V0 m0::keys"));
}

#[test]
fn require_coverage_of_all_paths_and_of_the_last_accessed_offset() {
    let p = Project::new(OBSERVATIONS);
    assert!(!plan(&p, "v1").contains("SEM V2"));
    let reason = plan(&p, "v2");
    assert_eq!(reason.matches("SEM V2 m0::pairs ").count(), 3);
    assert!(reason.contains("SEM V2 m0::windows "));
    let source = r#"fn read(input:Array<u16>, flag:bool):u64 {
        var i:usize=0;
        var total:u64=0;
        while i + 2 <= input.len() {
            if flag { total += 7; }
            total += input.at(i + 1) as u64;
            i += 2;
        }
        return total;
    }
    fn main():i32 { let a:Array<u16>=[1,2,3,4]; assert(read(a,false)==6); return 0; }"#;
    for variant in [
        source.to_owned(),
        source
            .replace("i + 2 <= input.len()", "input.len() >= 2 + i")
            .replace("i + 1", "1 + i"),
        source.replace("i + 2 <= input.len()", "i + 1 < input.len()"),
        source.replace("total += 7;", "i += 2; continue;"),
    ] {
        assert!(
            plan(&Project::new(&variant), "v2").contains("SEM V2 m0::read"),
            "{variant}"
        );
    }
    for variant in [
        source.replace("i + 1", "i + 2"),
        source.replace("total += 7;", "i += 1;"),
        source.replace("i + 2 <= input.len()", "i + 1 <= input.len()"),
        source.replace("i + 2 <= input.len()", "flag || i + 2 <= input.len()"),
        OBSERVATIONS.replace("i + 3 > input.len()", "i + 2 > input.len()"),
    ] {
        let reason = plan(&Project::new(&variant), "v3");
        assert!(
            !reason.contains("SEM V0 m0::read ") && !reason.contains("SEM V0 m0::windows "),
            "{variant}"
        );
    }
}

#[test]
fn typed_reductions_bind_width_and_field_without_changing_faults() {
    let p = Project::new(OBSERVATIONS);
    assert!(!plan(&p, "v2").contains("SEM V3"));
    let reason = plan(&p, "v3");
    assert!(reason.contains("SEM V3 m0::words") && reason.contains("SEM V3 m0::amounts"));
    let ir = String::from_utf8(emit(&p, "v3", "optimize").stdout).unwrap();
    assert!(ir.contains("%typed.safe = icmp ule i64 %typed.n, 281479271743489"));
    assert!(ir.contains("%typed.safe = icmp ule i64 %typed.n, 4294967297"));
    assert!(ir.contains("i64 %typed.i, i32 1, i32 1"));
    for variant in [
        OBSERVATIONS.replace("1 + i;", "2 + i;"),
        OBSERVATIONS.replace("value + total", "value + value"),
        OBSERVATIONS.replace("value + total", "value + total + 1"),
        OBSERVATIONS.replace("let value =", "assert(i < 100); let value ="),
        OBSERVATIONS.replace("input.at(i).amount.units as u64", "input.at(i).key + 0"),
    ] {
        assert!(
            !plan(&Project::new(&variant), "v3").contains("SEM V3 m0::amounts"),
            "{variant}"
        );
    }
}

#[test]
fn arbitrary_elements_keep_their_own_representation_and_operations() {
    let source = r#"
    struct Entry<T> {
        pub weight:u16;
        pub payload:T;
        new(w:u16, x:T) {self.weight=w; self.payload=x;}
    }
    fn weights<T>(rows:Array<Entry<T>>):u64 {
        var i:usize=0;
        var total:u64=0;
        while i<rows.len() {
            total += rows.at(i).weight as u64;
            i+=1;
        }
        return total;
    }
    fn truth(data:Array<bool>):usize {
        var count:usize=0;
        var i:usize=0;
        while i<data.len() {
            if data.at(i) {count+=1;}
            i+=1;
        }
        return count;
    }
    fn magnitude(data:Array<f64>):f64 {
        var n:f64=0.0;
        var i:usize=0;
        while i<data.len() {n+=data.at(i); i+=1;}
        return n;
    }
    fn main():i32 {
        var a:Array<Entry<i32>>=[];
        a.push(Entry<i32>.new(65535,-1));
        a.push(Entry<i32>.new(101,2));
        var b:Array<Entry<bool>>=[];
        b.push(Entry<bool>.new(6,true));
        assert(weights(a)==65636);
        assert(weights(b)==6);
        let c:Array<bool>=[true,false,true];
        assert(truth(c)==2);
        let d:Array<f64>=[1.0,2.0,0.5];
        assert(magnitude(d)==3.5);
        return 0;
    }"#;
    let p = Project::new(source);
    let explanation = plan(&p, "v3");
    assert!(explanation.contains("element=f64") && explanation.contains("element=bool"));
    assert!(explanation.contains("SEM V3 m0::weights"));
    assert!(!explanation.contains("SEM V3 m0::magnitude"));
    let run = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&p.0)
        .env("CLUST_SEMANTIC", "v3")
        .env("CLUST_PURO", "optimize")
        .env_remove("CLUST_PURO_TRIALS")
        .args(["run", "main.cl", "--release", "--overflow-checks=on"])
        .output()
        .unwrap();
    assert!(
        run.status.success(),
        "{}",
        String::from_utf8_lossy(&run.stderr)
    );
}

#[test]
fn wrapping_arithmetic_does_not_authorize_affine_bounds() {
    let p = Project::new(OBSERVATIONS);
    let emit_unchecked = |stage: &str| {
        Command::new(env!("CARGO_BIN_EXE_clust"))
            .current_dir(&p.0)
            .env("CLUST_SEMANTIC", stage)
            .env("CLUST_PURO", "optimize")
            .env("CLUST_PURO_EXPLAIN", "1")
            .env_remove("CLUST_PURO_TRIALS")
            .args(["emit-llvm", "main.cl", "--release", "--overflow-checks=off"])
            .output()
            .unwrap()
    };
    let reference = emit_unchecked("u3");
    assert!(reference.status.success());
    for stage in ["v3", "a3"] {
        let result = emit_unchecked(stage);
        assert!(result.status.success());
        assert!(!String::from_utf8_lossy(&result.stderr).contains("SEM V"));
        assert_eq!(result.stdout, reference.stdout);
    }
}

#[test]
fn typed_reads_retain_nested_owners_on_return_and_unwind() {
    let source = r#"
class Item {
    pub id: u16;
    new(id: u16) { self.id = id; }
    drop() {print(self.id);}
}
enum Payload { Some(Item), None }
class Row {
    pub id: u16;
    pub value: Payload;
    new(id: u16, value: Payload) { self.id = id; self.value = value; }
    drop() {print(self.id);}
}
fn total(rows:Array<Row>):u64 {
    var i:usize=0;
    var n:u64=0;
    while i<rows.len() {
        n+=rows.at(i).id as u64;
        i+=1;
    }
    return n;
}
fn count(lists:Array<Array<Row>>):usize {
    var i:usize=0;
    var n:usize=0;
    while i<lists.len() {
        n+=lists.at(i).len();
        i+=1;
    }
    return n;
}
fn main():i32 {
    var rows:Array<Row>=[];
    rows.push(Row.new(1,Payload.Some(Item.new(2))));
    rows.push(Row.new(3,Payload.None));
    assert(total(rows)==4);
    var lists:Array<Array<Row>>=[];
    lists.push(rows);
    assert(count(lists)==2);
    print(0);
    return 0;
}
"#;
    for (input, status, trace) in [
        (source.to_owned(), 0, "0123"),
        (
            source.replace("count(lists)==2", "count(lists)==0"),
            101,
            "123",
        ),
    ] {
        let p = Project::new(&input);
        let reason = plan(&p, "v3");
        assert!(reason.contains("SEM V0 m0::count proved read"));
        assert!(reason.contains("SEM V0 m0::total proved read"));
        assert!(!reason.contains("SEM V3 m0::total"));
        let run = |stage: &str| {
            Command::new(env!("CARGO_BIN_EXE_clust"))
                .current_dir(&p.0)
                .env("CLUST_SEMANTIC", stage)
                .env("CLUST_PURO", "optimize")
                .env_remove("CLUST_PURO_TRIALS")
                .args(["run", "main.cl", "--release", "--overflow-checks=on"])
                .output()
                .unwrap()
        };
        let baseline = run("u3");
        let candidate = run("v3");
        assert_eq!(candidate.status.code(), Some(status));
        assert_eq!(candidate.stdout, trace.as_bytes());
        assert_eq!(candidate.status, baseline.status);
        assert_eq!(candidate.stdout, baseline.stdout);
        assert_eq!(candidate.stderr, baseline.stderr);
    }
}

#[test]
fn affine_bounds_cover_both_edges_and_all_offset_boundaries() {
    // All four forms of each guard have the same least legal array length at i=0.
    let guards = [
        ("while i+D < input.len() {", 1),
        ("while input.len() > i+D {", 1),
        ("while true { if i+D >= input.len() {break;}", 1),
        ("while true { if input.len() <= i+D {break;}", 1),
        ("while i+D <= input.len() {", 0),
        ("while input.len() >= i+D {", 0),
        ("while true { if i+D > input.len() {break;}", 0),
        ("while true { if input.len() < i+D {break;}", 0),
    ];
    let mut source = String::new();
    let mut main = String::from("fn main():i32 {let a:Array<u16>=[1,2,3];");
    let mut expected = Vec::new();
    for (form, (guard, extra)) in guards.iter().enumerate() {
        for d in 0..=3 {
            for k in 0..=3 {
                let name = format!("probe{form}{d}{k}");
                let header = guard.replace('D', &d.to_string());
                source.push_str(&format!(
                    "fn {name}(input:Array<u16>, start:usize):u64 {{
                        var i:usize = start;
                        var n:u64 = 0;
                        {header}
                            n += input.at(i+{k}) as u64;
                            i += 3;
                        }}
                        return n;
                    }}\n"
                ));
                main.push_str(&format!("assert({name}(a,12)==0);"));
                expected.push((name, k < d + extra));
            }
        }
    }
    source.push_str(&main);
    source.push_str("return 0;}");
    let reason = plan(&Project::new(&source), "v2");
    for (name, safe) in expected {
        let marker = format!("SEM V0 m0::{name} proved read");
        assert_eq!(reason.contains(&marker), safe, "{name}");
    }
}

#[test]
fn phase_boundaries_keep_the_v3_control_and_observe_analysis_mode() {
    let source = kernel("world");
    let p = Project::new(&source);
    let explanation = plan(&p, "a0");
    assert!(explanation.contains("LIRA functions with logical candidates="));
    assert!(explanation.contains("SEAL logical candidates after COLI="));
    assert!(explanation.contains("ARCO weighted schedule="));
    assert_eq!(
        emit(&p, "a0", "optimize").stdout,
        emit(&p, "v3", "optimize").stdout
    );
    assert_eq!(
        emit(&p, "a0", "analyze").stdout,
        emit(&p, "off", "off").stdout
    );
    assert!(!String::from_utf8_lossy(&emit(&p, "a0", "off").stderr).contains("LIRA "));
    for selector in ["a8", "a8.2", "a8.3", "a8.4"] {
        assert!(emit(&p, selector, "optimize").status.success());
    }
    for selector in [
        "a8-extra",
        "a8.2-extra",
        "a8.20",
        "a8.3-extra",
        "a8.30",
        "a8.4-extra",
        "a8.40",
    ] {
        let unsupported = emit(&p, selector, "optimize");
        assert!(!unsupported.status.success());
        assert!(String::from_utf8_lossy(&unsupported.stderr).contains("CLUST_SEMANTIC"));
    }
}

const PLANNING: &str = include_str!("../../../performance/universality/planning.cl");

#[test]
fn two_index_reads_require_both_live_values_on_every_path() {
    let source = r#"fn read(input:Array<u16>, start:usize, flag:bool):u64 {
        var i:usize=0;
        var base:usize=start;
        var n:u64=0;
        while base + i + 2 <= input.len() {
            if flag { n+=1; }
            n+=input.at(i + (base + 1)) as u64;
            i+=2;
        }
        return n;
    }
    fn main():i32 {let a:Array<u16>=[1,2,3,4]; assert(read(a,0,false)==6); return 0;}"#;
    let initial = Project::new(PLANNING);
    assert!(!plan(&initial, "a0").contains("SEAL A1"));
    assert_eq!(
        plan(&initial, "a1").matches("SEAL A1 m0::window ").count(),
        2
    );
    for good in [
        source.to_owned(),
        source.replace(
            "base + i + 2 <= input.len()",
            "input.len() > 1 + (i + base)",
        ),
        source.replace("i + (base + 1)", "1 + (base + i)"),
    ] {
        assert!(plan(&Project::new(&good), "a1").contains("SEAL A1 m0::read "));
    }
    for bad in [
        source.replace("n+=1;", "i+=1;"),
        source.replace("n+=1;", "base+=1;"),
        source.replace("i + (base + 1)", "base + i + 2"),
        source.replace("i + (base + 1)", "i + (start + 1)"),
        source.replace("base + i + 2 <=", "flag || base + i + 2 <="),
        source.replace("i + (base + 1)", "i + i + 1"),
    ] {
        let p = Project::new(&bad);
        assert!(!plan(&p, "a1").contains("SEM V0 m0::read "), "{bad}");
        assert_eq!(
            emit(&p, "a0", "optimize").stdout,
            emit(&p, "a1", "optimize").stdout
        );
    }
}

#[test]
fn private_integer_writes_do_not_invalidate_unrelated_read_bounds() {
    let source = kernel("kv").replace("core.bytes.append_range", "core.bytes.append_zeros");
    let p = Project::new(&source);
    assert!(!plan(&p, "a1").contains("SEM V0 m0::kv "));
    let log = plan(&p, "a2");
    assert_eq!(log.matches("SEAL A2 m0::kv ").count(), 4);
    assert!(log.contains("SEM S4 m0::kv"));
    let p = Project::new(PLANNING);
    assert!(plan(&p, "a2").contains("SEAL A2 m0::gather "));
    for bad in [
        PLANNING.replace("fn gather(input:", "fn gather(var input:"),
        PLANNING.replace("scratch.push(1);", "scratch.push(1); i += 1;"),
        PLANNING
            .replace(
                "fn gather(",
                "fn change(var a:Array<u16>){a.push(1);}\nfn gather(",
            )
            .replace("scratch.push(1);", "change(scratch);"),
        PLANNING.replace(
            "total += input.at(i) as u64;",
            "total += input.at(i+1) as u64;",
        ),
    ] {
        let q = Project::new(&bad);
        assert!(!plan(&q, "a2").contains("SEM V0 m0::gather "), "{bad}");
    }
}

#[test]
fn arco_narrows_only_proved_contiguous_words_and_keeps_wide_fallback() {
    let p = Project::new(OBSERVATIONS);
    assert!(!plan(&p, "a2").contains("ARCO A3 "));
    let out = emit(&p, "a3", "optimize");
    let log = String::from_utf8_lossy(&out.stderr);
    assert!(out.status.success(), "{log}");
    let ir = String::from_utf8(out.stdout).unwrap();
    assert!(ir.contains("%typed.safe = icmp ule i64 %typed.n, 281479271743489"));
    assert!(ir.contains("%typed.safe = icmp ule i64 %typed.n, 4294967297"));
    if cfg!(target_arch = "aarch64") {
        assert_eq!(log.matches("ARCO A3 ").count(), 1);
        assert!(log.contains("accumulator=u32 min=16 max=65537 fallback=u64"));
        assert!(ir.contains("%arco.fits = icmp ule i64 %typed.n, 65537"));
        assert!(ir.contains("%arco.enough = icmp uge i64 %typed.n, 16"));
        assert!(ir.contains("%arco.result = zext i32 %arco.sum to i64"));
    } else {
        assert!(!ir.contains("%arco.use32"));
    }
    let strided = OBSERVATIONS.replace(".amount.units as u64", ".amount.code as u64");
    let q = Project::new(&strided.replace("input.at(i) as u64", "0 as u64"));
    assert!(!plan(&q, "a3").contains("ARCO A3 "));
}

fn check_observable_overflow(p: &Project, before: &str, after: &str) {
    let run = |stage: &str| {
        Command::new(env!("CARGO_BIN_EXE_clust"))
            .current_dir(&p.0)
            .env("CLUST_SEMANTIC", stage)
            .env("CLUST_PURO", "optimize")
            .env_remove("CLUST_PURO_TRIALS")
            .args(["run", "main.cl", "--release", "--overflow-checks=on"])
            .output()
            .unwrap()
    };
    let old = run(before);
    let new = run(after);
    assert_eq!(old.status.code(), Some(101));
    assert_eq!(old.stdout, b"7");
    assert_eq!(new.status, old.status);
    assert_eq!(new.stdout, old.stdout);
    assert_eq!(new.stderr, old.stderr);
}

#[test]
fn paired_indices_keep_the_first_checked_overflow() {
    let source = format!(
        "{}{}",
        PLANNING.split("fn gather").next().unwrap(),
        r#"
        fn main():i32 {
            let input:Array<u16>=[1,2];
            print(7);
            println(window(input,18446744073709551615));
            return 0;
        }"#
    );
    let p = Project::new(&source);
    assert!(plan(&p, "a3").contains("SEAL A1 m0::window "));
    check_observable_overflow(&p, "v3", "a3");
}

#[path = "../../../compiler/service_plan.rs"]
mod service_plan;

const TELEMETRY: &str = r#"
extern "C" fn collect(channel:i32, bytes:Array<u8>):i32;
fn capture(sensor:i32, data:Array<u8>):i32 {
    unsafe* { collect(sensor, data); }
    return data.len() as i32;
}
pub extern "C" fn telemetry(data:Array<u8>, key:i32):i32 {
    let sensor = key;
    return capture(sensor, data);
}
"#;

fn service_ir(source: &str, stage: &str, mode: &str) -> String {
    let output = emit(&Project::new(source), stage, mode);
    let diagnostics = String::from_utf8_lossy(&output.stderr);
    assert!(
        output.status.success() && !diagnostics.contains("emission fallback"),
        "{diagnostics}"
    );
    String::from_utf8(output.stdout).unwrap()
}

#[test]
fn service_binds_a_renamed_export_and_transitive_callbacks() {
    use service_plan::Owner;
    let ir = service_ir(TELEMETRY, "f0", "optimize");
    let exports = &["telemetry(read,i32)->i32"];
    let owner = Owner {
        input_limit: 64,
        output_limit: 4,
        independent_turns: true,
        exclusive_streams: true,
        callbacks: &["collect(i32,read)->i32"],
    };
    assert!(owner.bind(&ir, exports));
    assert!(!ir.contains("clust.points."));
    assert!(!owner.bind(&ir, &[]));
    assert!(!owner.bind(&ir, &["telemetry(read,i64)->i32"]));
    assert!(!owner.bind(&ir, &[exports[0], "missing(read,i32)->i32"]));
    assert!(!owner.bind(&ir.repeat(2), exports));
    assert!(!Owner {
        callbacks: &[],
        ..owner
    }
    .bind(&ir, exports));
    assert!(!Owner {
        callbacks: &["collect(i32,write)->i32"],
        ..owner
    }
    .bind(&ir, exports));
    assert!(!Owner {
        exclusive_streams: false,
        ..owner
    }
    .bind(&ir, exports));
    assert!(!Owner {
        independent_turns: false,
        ..owner
    }
    .bind(&ir, exports));
    assert!(!Owner {
        input_limit: usize::MAX,
        ..owner
    }
    .bind(&ir, exports));
    assert!(!Owner {
        output_limit: 0,
        ..owner
    }
    .bind(&ir, exports));
    let renamed = TELEMETRY
        .replace("telemetry", "samples")
        .replace("collect", "publish");
    let next = service_ir(&renamed, "f1", "optimize");
    assert!(!owner.bind(&next, exports));
    let new_owner = Owner {
        callbacks: &["publish(i32,read)->i32"],
        ..owner
    };
    assert!(new_owner.bind(&next, &["samples(read,i32)->i32"]));
}

#[test]
fn point_keys_require_stable_copies_and_an_explicit_observer() {
    use service_plan::{Owner, Points};
    let owner = Owner {
        input_limit: 64,
        output_limit: 4,
        independent_turns: true,
        exclusive_streams: true,
        callbacks: &["collect(i32,read)->i32"],
    };
    let exports = &["telemetry(read,i32)->i32"];
    let contract = || Points {
        observer: exports[0],
        key_argument: 1,
        private_points: true,
        synchronous_reply: true,
    };
    let ir = service_ir(TELEMETRY, "f1", "optimize");
    assert!(owner.bind_points(&ir, exports, contract()));
    for invalid in [
        Points {
            private_points: false,
            ..contract()
        },
        Points {
            synchronous_reply: false,
            ..contract()
        },
        Points {
            key_argument: 0,
            ..contract()
        },
        Points {
            key_argument: 12,
            ..contract()
        },
        Points {
            observer: "capture(i32,read)->i32",
            ..contract()
        },
    ] {
        assert!(!owner.bind_points(&ir, exports, invalid));
    }
    let duplicate = format!(
        "{ir}\n{}",
        ir.lines()
            .find(|line| line.starts_with("; clust.points."))
            .unwrap()
    );
    assert!(!owner.bind_points(&duplicate, exports, contract()));
    assert!(!owner.bind_points(
        &service_ir(TELEMETRY, "f0", "optimize"),
        exports,
        contract()
    ));
    for change in [
        "let sensor = key + 1;",
        "var sensor = key; sensor += 1;",
        "var sensor = key; modify(sensor);",
    ] {
        let source =
            TELEMETRY.replace("let sensor = key;", change) + "fn modify(var n:i32){ n += 1; }";
        let ir = service_ir(&source, "f1", "optimize");
        assert!(!ir.contains("clust.points."), "{change}");
        assert!(!owner.bind_points(&ir, exports, contract()));
    }
}

#[test]
fn service_offers_are_checked_opt_in_only() {
    for (stage, mode) in [("a3", "optimize"), ("f1", "off"), ("f1", "analyze")] {
        let ir = service_ir(TELEMETRY, stage, mode);
        assert!(!ir.contains("clust.service.") && !ir.contains("clust.points."));
    }
    let scalar = r#"pub extern "C" fn telemetry(key:i32):i32 { return key; }"#;
    assert!(!service_ir(scalar, "f1", "optimize").contains("clust.service."));
    let project = Project::new(TELEMETRY);
    let output = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_SEMANTIC", "f1")
        .env("CLUST_PURO", "optimize")
        .args(["emit-llvm", "main.cl", "--release", "--overflow-checks=off"])
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(!String::from_utf8(output.stdout)
        .unwrap()
        .contains("clust.service."));
}

#[test]
fn service_requires_the_right_ordinal_even_for_identical_types() {
    use service_plan::{Owner, Points};
    let owner = Owner {
        input_limit: 64,
        output_limit: 4,
        independent_turns: true,
        exclusive_streams: true,
        callbacks: &["collect(i32,read)->i32"],
    };
    let source = TELEMETRY.replace(", key:i32)", ", ignored:i32, key:i32)");
    let ir = service_ir(&source, "f1", "optimize");
    let exports = &["telemetry(read,i32,i32)->i32"];
    let key = |key_argument| Points {
        observer: exports[0],
        key_argument,
        private_points: true,
        synchronous_reply: true,
    };
    assert!(owner.bind_points(&ir, exports, key(2)));
    assert!(!owner.bind_points(&ir, exports, key(1)));
}

#[test]
fn service_does_not_weaken_export_checks() {
    let source = r#"pub extern "C" fn step(var values: Array<u8>, port:i32): i32 {
       values.push(port as u8);
       return port;
    }"#;
    let project = Project::new(source);
    let base = emit(&project, "a3", "optimize");
    assert!(!base.status.success());
    for stage in ["f0", "f1", "f2", "f3"] {
        let checked = emit(&project, stage, "optimize");
        assert_eq!(checked.status, base.status);
        assert_eq!(checked.stderr, base.stderr);
        assert!(checked.stdout.is_empty());
    }
}

const PACKET_RELAY: &str = include_str!("../../../performance/specializations/buffers.cl");

#[test]
fn direct_buffers_need_a_matching_private_host() {
    use service_plan::{Buffers, Owner};
    let owner = Owner {
        input_limit: 64,
        output_limit: 65,
        independent_turns: true,
        exclusive_streams: true,
        callbacks: &["acquire(i64,write)->i32", "publish(i64,read)->i32"],
    };
    let export = "relay(i64,usize)->i32";
    let lease = || Buffers {
        fill: "acquire",
        append: Some("publish"),
        outputs: 1,
        total_input: true,
        private_commit: true,
        replay_safe: true,
        scratch_unobservable: true,
    };
    let project = Project::new(PACKET_RELAY);
    for stage in ["f2", "f3"] {
        let output = Command::new(env!("CARGO_BIN_EXE_clust"))
            .current_dir(&project.0)
            .env("CLUST_SEMANTIC", stage)
            .env("CLUST_PURO", "optimize")
            .args(["emit-llvm", "main.cl", "--release", "--overflow-checks=off"])
            .output()
            .unwrap();
        assert!(output.status.success());
        assert!(!String::from_utf8_lossy(&output.stdout).contains(".clust.f2"));
    }
    let ir = service_ir(PACKET_RELAY, "f2", "optimize");
    assert!(owner.bind_buffers(&ir, export, lease()));
    assert!(ir.contains("define i32 @relay("));
    assert!(ir.contains("define i32 @relay.clust.f2("));
    for bad in [
        Buffers {
            total_input: false,
            ..lease()
        },
        Buffers {
            private_commit: false,
            ..lease()
        },
        Buffers {
            replay_safe: false,
            ..lease()
        },
        Buffers {
            scratch_unobservable: false,
            ..lease()
        },
        Buffers {
            outputs: 2,
            ..lease()
        },
        Buffers {
            fill: "other",
            ..lease()
        },
        Buffers {
            append: Some("other"),
            ..lease()
        },
    ] {
        assert!(!owner.bind_buffers(&ir, export, bad));
    }
    let missing = ir.replace("define i32 @relay.clust.f2(", "define i32 @unbound(");
    assert!(!owner.bind_buffers(&missing, export, lease()));
    let duplicate = format!(
        "{ir}\n{}",
        ir.lines()
            .find(|line| line.starts_with("; clust.buffers."))
            .unwrap()
    );
    assert!(!owner.bind_buffers(&duplicate, export, lease()));
    for (stage, mode) in [
        ("f1", "optimize"),
        ("f2", "analyze"),
        ("f2", "off"),
        ("f3", "analyze"),
        ("f3", "off"),
    ] {
        let ir = service_ir(PACKET_RELAY, stage, mode);
        assert!(!ir.contains("clust.buffers.") && !ir.contains(".clust.f2("));
    }
}

#[test]
fn seal_rejects_partial_or_observable_byte_transfers() {
    let source = PACKET_RELAY;
    for (old, new) in [
        (
            "append_zeros(packet, count)",
            "append_zeros(packet, count + 1)",
        ),
        ("packet.reserve(count)", "packet.reserve(count + 1)"),
        ("acquire(ticket, packet)", "acquire(ticket + 1, packet)"),
        (
            "acquire(ticket, packet);",
            "acquire(ticket, packet); acquire(ticket, packet);",
        ),
        (
            "var reply: Array<u8> = [];",
            "packet.push(7); var reply: Array<u8> = [];",
        ),
        (
            "reply.push(0);",
            "if reply.capacity() > 0 { reply.push(0); }",
        ),
        (
            "reply.push(0);",
            "var empty: Array<u8> = []; reply = empty;",
        ),
        (
            "publish(ticket, reply);",
            "publish(ticket, reply); publish(ticket, reply);",
        ),
        ("return 1;", "return reply.len() as i32;"),
        (
            "transform(packet, reply);",
            "while reply.len() < 1 { transform(packet, reply); }",
        ),
    ] {
        let edited = source.replace(old, new);
        assert_ne!(edited, source);
        for stage in ["f2", "f3"] {
            let ir = service_ir(&edited, stage, "optimize");
            assert!(
                !ir.contains("clust.buffers.") && !ir.contains(".clust.f2("),
                "{stage} {new}"
            );
        }
    }
}

#[test]
fn seal_recovers_the_transfer_from_reordered_names_and_without_reserve() {
    let changed = PACKET_RELAY
        .replace("relay(", "scrub(")
        .replace("acquire(", "copy_all(")
        .replace("publish(", "commit_all(")
        .replace("packet.reserve(count);", "");
    let ir = service_ir(&changed, "f2", "optimize");
    assert!(ir.contains("; clust.buffers.v1 @scrub(i64,usize)->i32 @copy_all @commit_all 1"));
    assert!(ir.contains("define i32 @scrub.clust.f2("));
}

#[test]
fn arco_prices_input_only_and_output_handlers_separately() {
    use service_plan::{Buffers, Owner};
    let owner = Owner {
        input_limit: 1024,
        output_limit: 1025,
        independent_turns: true,
        exclusive_streams: true,
        callbacks: &["acquire(i64,write)->i32", "publish(i64,read)->i32"],
    };
    let export = "inspect(i64,usize)->i32";
    let lease = || Buffers {
        fill: "acquire",
        append: None,
        outputs: 0,
        total_input: true,
        private_commit: true,
        replay_safe: true,
        scratch_unobservable: true,
    };
    let (prefix, _) = PACKET_RELAY
        .split_once("    var reply: Array<u8> = [];")
        .unwrap();
    let source = format!(
        "{}    return packet.len() as i32;\n}}",
        prefix.replace("relay(", "inspect(")
    );
    let old = service_ir(&source, "f2", "optimize");
    assert_eq!(owner.buffer_limits(&old, export, lease()), Some((0, 0)));
    let ir = service_ir(&source, "f3", "optimize");
    let relay = service_ir(PACKET_RELAY, "f3", "optimize");
    if !cfg!(all(target_os = "macos", target_arch = "aarch64")) {
        for code in [ir, relay] {
            assert!(!code.contains("clust.buffers.") && !code.contains(".clust.f2("));
        }
        return;
    }
    assert!(owner.bind_buffers(
        &relay,
        "relay(i64,usize)->i32",
        Buffers {
            append: Some("publish"),
            outputs: 1,
            ..lease()
        }
    ));
    let offer = "; clust.buffers.v2 @inspect(i64,usize)->i32 @acquire 0 384 0";
    assert!(ir.contains(offer));
    assert_eq!(owner.buffer_limits(&ir, export, lease()), Some((384, 0)));
    assert!(!owner.bind_buffers(&ir, export, lease()));
    let bind = |code: &str| owner.buffer_limits(code, export, lease());
    for tail in [
        "",
        " 384",
        " 384 0 extra",
        " +384 0",
        " 384  0",
        " 1 2",
        " 2048 2048",
        " 18446744073709551616 0",
        " 384 -1",
    ] {
        assert_eq!(bind(&ir.replace(" 384 0", tail)), None, "{tail}");
    }
    for bad in [
        ir.replace("buffers.v2", "buffers.v3"),
        ir.replace("buffers.v2", "buffers.v1"),
        ir.replace(offer, ""),
        ir.replace(offer, &offer.replace("acquire", "unknown")),
        ir.replace("define i32 @inspect.clust.f2(", "define i32 @other("),
        format!("{ir}\n; clust.buffers.v1 @{export} @acquire 0"),
        format!("{ir}\n{offer}"),
    ] {
        assert_eq!(bind(&bad), None);
    }
    assert_eq!(
        owner.buffer_limits(
            &ir,
            export,
            Buffers {
                replay_safe: false,
                ..lease()
            }
        ),
        None
    );
}

const RELATIONS: &str = include_str!("../../../performance/universality/relations.cl");

#[test]
fn paired_lengths_and_strides_need_both_captures() {
    let count = |code: &str, stage: &str, name: &str| {
        plan(&Project::new(code), stage)
            .matches(&format!("SEM V0 m0::{name} "))
            .count()
    };
    assert_eq!(count(RELATIONS, "f3", "paired"), 0);
    assert_eq!(count(RELATIONS, "a4", "paired"), 2);
    assert_eq!(count(RELATIONS, "a4", "zip"), 1);
    for changed in [
        RELATIONS.replace("left.len() + 1 >", "left.len() >"),
        RELATIONS.replace("left.len() + 1 >", "left.len() + 1 <"),
        RELATIONS.replace("offset + (i * 2 + 1)", "offset + (i * 2 + 2)"),
        RELATIONS.replace("offset + (i * 2 + 1)", "offset + (i * 3 + 1)"),
        RELATIONS.replace("if left.len() + 1 >", "if offset == 1 && left.len() + 1 >"),
        RELATIONS.replace(
            "total += right.at(offset",
            "i += 1; total += right.at(offset",
        ),
    ] {
        assert_eq!(count(&changed, "a4", "paired"), 1, "{changed}");
    }
    for changed in [
        RELATIONS.replace("if left.len() !=", "if left.len() =="),
        RELATIONS.replace("if left.len() !=", "if left.len() <"),
        RELATIONS.replace("right.at(i)", "right.at(i + 1)"),
    ] {
        assert_eq!(count(&changed, "a4", "zip"), 0);
    }
    let p = Project::new(RELATIONS);
    assert_eq!(
        emit(&p, "a4", "analyze").stdout,
        emit(&p, "off", "off").stdout
    );
}

const EFFECTS: &str = include_str!("../../../performance/universality/effects.cl");

#[test]
fn seal_checks_the_actual_argument_and_each_transitive_call() {
    let candidate = Project::new(EFFECTS);
    let pending = plan(&candidate, "a4");
    let proved = plan(&candidate, "a5");
    for name in ["fields", "inspect", "summarize"] {
        let marker = format!("SEM V0 m0::{name} ");
        assert!(!pending.contains(&marker));
        assert_eq!(proved.matches(&marker).count(), 1);
        assert!(proved.contains(&format!(
            "SEAL A5 m0::{name} independent calls=1 verified reads=1"
        )));
    }
    let alias = EFFECTS.replace("forward(streams.history, 5)", "forward(streams.source, 5)");
    let log = plan(&Project::new(&alias), "a5");
    assert!(!log.contains("SEM V0 m0::fields "));
    assert!(log.contains("SEM V0 m0::inspect "));
    let opaque = |old: &str, new: &str| {
        let code = format!(
            "extern \"C\" fn unknown(v:i32):i32;\n{}",
            EFFECTS.replace(old, new)
        );
        plan(&Project::new(&code), "a5")
    };
    let log = opaque(
        "output.push(value);",
        "output.push(value); unsafe* { unknown(value as i32); }",
    );
    assert!(!log.contains("SEM V0 m0::fields "));
    assert!(!log.contains("SEM V0 m0::summarize "));
    let log = opaque(
        "total += count(streams.history) as u64;",
        "unsafe* { total += unknown(1) as u64; }",
    );
    assert!(!log.contains("SEM V0 m0::inspect "));
    assert_eq!(
        emit(&candidate, "a5", "analyze").stdout,
        emit(&candidate, "off", "off").stdout
    );
}

#[test]
fn closed_call_proofs_keep_the_first_observable_fault() {
    let source = format!(
        "{}{}",
        EFFECTS.split("pub extern").next().unwrap().replace(
            "output.push(value);",
            "output.push(value); let x:u8 = value + 249;"
        ),
        "fn main():i32 { let data:Array<u8>=[4,5]; print(7); println(summarize(data)); return 0; }"
    );
    let p = Project::new(&source);
    assert!(plan(&p, "a5").contains("SEM V0 m0::summarize "));
    check_observable_overflow(&p, "a4", "a5");
}

#[test]
fn arco_prices_dispatch_and_omits_a_second_loop_for_short_calls() {
    let p = Project::new(OBSERVATIONS);
    let out = emit(&p, "a6", "optimize");
    assert!(out.status.success());
    let ir = String::from_utf8(out.stdout).unwrap();
    if cfg!(target_arch = "aarch64") {
        assert!(ir.contains("%arco.distance = sub i64 %typed.n, 16"));
        assert!(ir.contains("%arco.use32 = icmp ule i64 %arco.distance, 65521"));
        assert_eq!(ir.matches("%arco.result = zext").count(), 1);
        assert!(ir.contains("typed.loop:"));
        let sum = PLANNING
            .split("fn words")
            .nth(1)
            .unwrap()
            .split("pub extern")
            .next()
            .unwrap();
        for n in [1, 15, 16, 31, 32, 33] {
            let code = format!("fn words{sum} pub extern \"C\" fn small():u64 {{var a:Array<u16>=[]; {} return words(a);}}", "a.push(123);".repeat(n));
            let small = Project::new(&code);
            let log = plan(&small, "a6");
            assert_eq!(
                log.contains("accumulator=u64 short callers"),
                n < 32,
                "{log}"
            );
            assert_eq!(
                log.contains("accumulator=u32 min=16 max=65537"),
                n >= 32,
                "{log}"
            );
        }
    } else {
        assert!(!ir.contains("%arco.use32"));
    }
}

fn graph_worklist_source() -> String {
    let kernels = include_str!("../../../performance/universality/kernels.cl");
    format!(
        "use core.bytes.append_zeros;\nfn word{}",
        kernels.split_once("fn word").unwrap().1
    )
}

#[test]
fn compact_worklist_needs_a_closed_owner_and_a_bound_for_every_push() {
    let program = graph_worklist_source();
    let p = Project::new(&program);
    let ir = |code: &str, stage: &str| {
        let result = emit(&Project::new(code), stage, "optimize");
        assert!(
            result.status.success(),
            "{}",
            String::from_utf8_lossy(&result.stderr)
        );
        String::from_utf8(result.stdout).unwrap()
    };
    assert!(!ir(&program, "a5").contains(".index32("));
    let compact = ir(&program, "a6");
    assert_eq!(
        emit(&p, "a6", "analyze").stdout,
        emit(&p, "off", "off").stdout
    );
    if cfg!(target_arch = "aarch64") {
        assert!(compact.contains("store i32 %small, ptr %slot"));
        assert!(compact.contains("%arco.copy"));
        let push = compact
            .split("define internal i8 @")
            .find(|s| s.lines().next().unwrap().contains(".index32("))
            .unwrap();
        assert!(push
            .split("\n}")
            .next()
            .unwrap()
            .contains("ptrtoint ptr getelementptr (i64, ptr null, i64 1)"));
    } else {
        assert!(!compact.contains(".index32("));
    }
    for bad in [
        program.replace("work.push(target)", "work.push(i)"),
        program.replace("work.push(root)", "work.push(4294967296)"),
        program.replace("work.reserve(n)", "work.reserve(8)"),
        program.replace("work.push(root);", "work.push(root); work.set(0,root);"),
    ] {
        assert!(!ir(&bad, "a6").contains(".index32("));
    }
}

#[test]
fn paired_lengths_keep_early_exits_and_checked_stride_arithmetic() {
    let source = format!(
        "{}{}",
        RELATIONS.split("pub extern").next().unwrap().replacen(
            "var i: usize = 0;",
            "var i: usize = 1;",
            1
        ),
        r#"
        fn main():i32 {
            let empty:Array<u8>=[];
            let a:Array<u8>=[1,2,3];
            let b:Array<u8>=[4,5,6,7];
            assert(zip(a,empty)==0);
            assert(zip(a,b)==0);
            assert(zip(empty,empty)==0);
            assert(paired(a,empty,18446744073709551615)==0);
            assert(paired(a,b,0)==10);
            print(7);
            println(paired(a,b,18446744073709551615));
            return 0;
        }"#
    );
    let p = Project::new(&source);
    assert_eq!(plan(&p, "a4").matches("SEM V0 m0::paired ").count(), 2);
    check_observable_overflow(&p, "f3", "a4");
}

#[test]
fn helper_proofs_reject_returned_loans_and_an_unresolved_chain() {
    let view = EFFECTS
        .replace(
            "fn count(",
            "fn view(a:Array<u8>):Array<u8>{ return a; }\nfn count(",
        )
        .replace("count(streams.history)", "count(view(streams.history))");
    assert!(!plan(&Project::new(&view), "a5").contains("SEM V0 m0::inspect "));
    let mut chained = EFFECTS.replace("count(streams.history)", "h5(streams.history)");
    chained.push_str("fn h0(a:Array<u8>):usize{return count(a);}");
    for n in 1..=5 {
        chained.push_str(&format!(
            "fn h{n}(a:Array<u8>):usize{{return h{}(a);}}",
            n - 1
        ));
    }
    let log = plan(&Project::new(&chained), "a5");
    assert!(!log.contains("SEM V0 m0::inspect "));
    assert!(log.contains("SEM V0 m0::fields "));
}

#[test]
fn release_review_rechecks_eligibility_without_changing_the_frozen_stages() {
    let kernels = Project::new(&graph_worklist_source());
    let prior = emit(&kernels, "a5", "optimize");
    let trial = emit(&kernels, "a6", "optimize");
    let review = emit(&kernels, "a7", "optimize");
    for output in [&prior, &trial, &review] {
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
    }
    assert_eq!(review.stdout, prior.stdout);
    if cfg!(target_arch = "aarch64") {
        assert!(String::from_utf8_lossy(&trial.stdout).contains(".index32("));
        assert!(String::from_utf8_lossy(&review.stderr)
            .contains("ARCO A7 m0::graph stride=8 rejected=index32 reason=measured-regression"));
    }
    let plain = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&kernels.0)
        .env("CLUST_SEMANTIC", "a7")
        .env("CLUST_PURO", "optimize")
        .env_remove("CLUST_PURO_EXPLAIN")
        .env_remove("CLUST_PURO_TRIALS")
        .args(["emit-llvm", "main.cl", "--release", "--overflow-checks=on"])
        .output()
        .unwrap();
    assert!(plain.status.success());
    assert_eq!(plain.stdout, review.stdout);
    for code in [RELATIONS, EFFECTS] {
        let p = Project::new(code);
        assert_eq!(plan(&p, "a7").matches("SEM V0 ").count(), 3);
        assert_eq!(
            emit(&p, "a7", "analyze").stdout,
            emit(&p, "off", "off").stdout
        );
        assert_eq!(
            emit(&p, "a7", "optimize").stdout,
            emit(&p, "a5", "optimize").stdout
        );
    }
}

#[test]
fn release_review_keeps_the_dynamic_guard_and_prunes_only_never_used_loops() {
    let p = Project::new(OBSERVATIONS);
    let ir = emit(&p, "a7", "optimize");
    assert!(ir.status.success());
    assert_eq!(ir.stdout, emit(&p, "a5", "optimize").stdout);
    if cfg!(target_arch = "aarch64") {
        assert!(plan(&p, "a7").contains("ARCO A7 contiguous u16 accumulator=u32 min=16 max=65537"));
        let sum = PLANNING
            .split("fn words")
            .nth(1)
            .unwrap()
            .split("pub extern")
            .next()
            .unwrap();
        for n in [1, 15, 16, 17, 31, 32] {
            let code = format!("fn words{sum} pub extern \"C\" fn small():u64 {{var a:Array<u16>=[]; {} return words(a);}}", "a.push(123);".repeat(n));
            let small = Project::new(&code);
            let log = plan(&small, "a7");
            assert_eq!(
                log.contains("accumulator=u64 short callers"),
                n < 16,
                "{log}"
            );
            assert_eq!(
                log.contains("accumulator=u32 min=16 max=65537"),
                n >= 16,
                "{log}"
            );
        }
    }
}

#[test]
fn fragments_preserve_the_original_checked_consumer() {
    let motion = kernel("world").replace("world(", "motion(");
    let records = record_source().replace("logs(", "aggregate(");
    let words = r#"
        fn words(input: Array<u16>): u64 {
            var i: usize = 0;
            var total: u64 = 0;
            while i < input.len() {
                total += input.at(i) as u64;
                i += 1;
            }
            return total + (i as u64);
        }
        pub extern "C" fn small(): u64 {
            var items: Array<u16> = [];
            items.push(12);
            return words(items);
        }
    "#;
    for (program, mark) in [
        (
            motion.replace("return total;", "return total + 1;"),
            "SEM S1 ",
        ),
        (
            records.replace("return count;", "return 7 + count * 3;"),
            "SEM S2 ",
        ),
        (
            motion
                .replace(
                    "let n = data.len()",
                    "let bias: u64 = 9; let n = data.len()",
                )
                .replace(
                    "return total;",
                    "if total > 10 { return total - bias; } return bias + total;",
                ),
            "SEM S1 ",
        ),
        (
            records
                .replace("var start: usize", "let bias: u64 = 3; var start: usize")
                .replace("return count;", "let next = count + bias; return next * 2;"),
            "SEM S2 ",
        ),
        (words.to_owned(), "SEM V3 "),
    ] {
        let p = Project::new(&program);
        assert!(!plan(&p, "a7").contains(mark), "{program}");
        let report = plan(&p, "a8");
        for token in [mark, "LIRA A8 ", "SEAL A8 ", "ARCO A8 "] {
            assert!(report.contains(token), "missing {token} in {report}");
        }
        let analyze = emit(&p, "a8", "analyze");
        let off = emit(&p, "off", "off");
        assert!(analyze.status.success() && off.status.success());
        assert_eq!(analyze.stdout, off.stdout);
    }
}

#[test]
fn fragments_decline_missing_live_state_and_unproved_effects() {
    let motion = kernel("world");
    let records = record_source();
    for (program, mark) in [
        (
            motion.replace("return total;", "return total + (tick as u64);"),
            "SEM S1 ",
        ),
        (
            motion.replace(
                "return total;",
                "if total > 0 { return x.at(0) as u64; } return total;",
            ),
            "SEM S1 ",
        ),
        (
            motion.replace("return total;", "return total + (j as u64);"),
            "SEM S1 ",
        ),
        (
            records.replace("return count;", "return count + (start as u64);"),
            "SEM S2 ",
        ),
        (
            motion
                .replace("& 255", "& 127")
                .replace("return total;", "return total + 1;"),
            "SEM S1 ",
        ),
        (
            records
                .replace("count += 1", "count += 2")
                .replace("return count;", "return count + 1;"),
            "SEM S2 ",
        ),
    ] {
        let p = Project::new(&program);
        let report = plan(&p, "a8");
        assert!(!report.contains(mark), "{program}\n{report}");
        assert_eq!(
            emit(&p, "a8", "optimize").stdout,
            emit(&p, "a7", "optimize").stdout
        );
    }
}

#[test]
fn inner_entries_bind_live_counters_after_branches_and_joins() {
    let motion = kernel("world").replace("world(", "shift(");
    let records = record_source().replace("logs(", "collect(");
    let typed = include_str!("../../../performance/universality/fragments.cl");
    for (program, family, outputs) in [
        (
            motion
                .replace("let n =", "if data.len() < 3 { return 61; } let n =")
                .replace(
                    "return total;",
                    "return total + (tick as u64) + (j as u64);",
                ),
            "SEM S1 ",
            "total,tick,index",
        ),
        (
            motion.replace("let n =", "if data.len() < 4 { return 5; } let n ="),
            "SEM S1 ",
            "total",
        ),
        (
            motion
                .replace("shift(data:", "shift(source:")
                .replace(
                    "let n =",
                    "if source.len() == 1 { return 61; } let first = source; let data = first; let n =",
                )
                .replace("return total;", "return total + (j as u64);"),
            "SEM S1 ",
            "total,index",
        ),
        (
            motion.replace("return total;", "return total + (tick as u64);"),
            "SEM S1 ",
            "total,tick",
        ),
        (
            motion.replace("return total;", "return total + (j as u64);"),
            "SEM S1 ",
            "total,index",
        ),
        (
            records
                .replace(
                    "var start: usize",
                    "var bias: u64 = 4; if data.len() > 5 { bias = 9; } var start: usize",
                )
                .replace("return count;", "return count + (start as u64) + bias;"),
            "SEM S2 ",
            "count,offset",
        ),
        (
            records
                .replace("var start: usize", "if data.len() > 2 { var start: usize")
                .replace("return count;", "return count; } return 3;"),
            "SEM S2 ",
            "count",
        ),
        (
            typed.replace(
                "var i: usize",
                "if input.len() < 3 { return 61; } var i: usize",
            ),
            "SEM V3 ",
            "total,index",
        ),
    ] {
        let p = Project::new(&program);
        assert!(!plan(&p, "a8").contains(family), "{program}");
        let report = plan(&p, "a8.2");
        for mark in [family, "LIRA A8.2 ", "SEAL A8.2 ", "ARCO A8.2 "] {
            assert!(report.contains(mark), "{program}\n{report}");
        }
        assert!(report.contains(&format!("outputs={outputs}\n")), "{report}");
        let analyze = emit(&p, "a8.2", "analyze");
        let off = emit(&p, "off", "off");
        assert!(analyze.status.success() && off.status.success());
        assert_eq!(analyze.stdout, off.stdout);
    }
}

#[test]
fn inner_entries_require_exact_seeds_loan_and_complete_outputs() {
    let motion = kernel("world").replace("let n =", "if data.len() < 3 { return 61; } let n =");
    let records = record_source()
        .replace(
            "var start: usize",
            "if data.len() < 2 { return 6; } var start: usize",
        )
        .replace("return count;", "return count + (start as u64);");
    // Even a consistent receiver in all three operations is insufficient
    // if the schedule would read the argument instead of this local array.
    let (prefix, scan) = records.split_once("var start: usize").unwrap();
    let local = format!(
        "{prefix}var other: Array<u8> = []; other.push(1); var start: usize{}",
        scan.replace("data", "other")
    );
    for program in [
        local,
        motion.replace(
            "return total;",
            "if total > 1 { return x.at(0) as u64; } return total + (j as u64);",
        ),
        motion.replace("while tick < 32", "if n > 6 { tick = 2; } while tick < 32"),
        motion.replace("tick += 1", "tick += 2"),
        records.replace("start = end + 1", "start = end + 2"),
        records.replace(
            "while start <",
            "if data.len() > 7 { start = 1; } while start <",
        ),
        records.replace("var start: usize = 0;", "var start: usize = 1;"),
        records.replace("count += 1", "count += 2"),
        records
            .replace(
                "var start: usize",
                "var other: Array<u8> = []; other.push(1); var start: usize",
            )
            .replace("while start < data.len()", "while start < other.len()"),
    ] {
        let p = Project::new(&program);
        let report = plan(&p, "a8.2");
        assert!(!report.contains("ARCO A8.2 "), "{program}\n{report}");
        assert_eq!(
            emit(&p, "a8.2", "optimize").stdout,
            emit(&p, "a8", "optimize").stdout
        );
    }
}

#[test]
fn inner_entries_execute_guarded_loops_and_restore_live_results() {
    // All three families run in an ordinary native program. This regression
    // needs no archived compiler, external data or benchmark runtime.
    let logs = record_source()
        .replace("pub extern \"C\" fn logs", "fn logs")
        .replace(
            "var start: usize",
            "if data.len()==1 {return 61;} var start: usize",
        )
        .replace("return count;", "return count + (start as u64);");
    let world = kernel("world")
        .split_once('\n')
        .unwrap()
        .1
        .replace("pub extern \"C\" fn world", "fn world")
        .replace("let n =", "if data.len()==1 {return 61;} let n =")
        .replace(
            "return total;",
            "return total + (tick as u64) + (j as u64);",
        );
    let words = include_str!("../../../performance/universality/entries.cl")
        .split("pub extern")
        .next()
        .unwrap();
    let main = r#"
        fn main(): i32 {
            var bytes: Array<u8> = [];
            assert(world(bytes)==32);
            assert(logs(bytes)==0);
            bytes.push(69);
            assert(world(bytes)==61);
            assert(logs(bytes)==61);
            bytes.push(82);
            assert(world(bytes)==166);
            assert(logs(bytes)==3);
            bytes.push(82);
            bytes.push(79);
            bytes.push(82);
            assert(logs(bytes)==7);
            bytes.push(10);
            assert(logs(bytes)==7);
            bytes.push(65);
            assert(logs(bytes)==9);
            var data: Array<u16> = [];
            assert(words(data)==7);
            data.push(65535);
            assert(words(data)==61);
            data.push(65535);
            assert(words(data)==131079);
            let longer: Array<u16> = [1,1,1,1,1,1];
            assert(words(longer)==24);
            return 0;
        }"#;
    let p = Project::new(&format!("{logs}\n{world}\n{words}\n{main}"));
    let report = plan(&p, "a8.2");
    for mark in [
        "outputs=total,tick,index",
        "outputs=count,offset",
        "outputs=total,index",
    ] {
        assert!(report.contains(mark), "{report}");
    }
    for selector in ["a8", "a8.2", "a8.3", "a8.4"] {
        let run = Command::new(env!("CARGO_BIN_EXE_clust"))
            .current_dir(&p.0)
            .env("CLUST_SEMANTIC", selector)
            .env("CLUST_PURO", "optimize")
            .env_remove("CLUST_PURO_TRIALS")
            .args(["run", "main.cl", "--release", "--overflow-checks=on"])
            .output()
            .unwrap();
        assert!(
            run.status.success(),
            "{selector}: {}",
            String::from_utf8_lossy(&run.stderr)
        );
    }
}

fn composed_run(project: &Project, stage: &str) -> Output {
    Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_SEMANTIC", stage)
        .env("CLUST_PURO", "optimize")
        .env("CLUST_RUSTC", project.0.join("missing-rustc"))
        .env("CLUST_CARGO", project.0.join("missing-cargo"))
        .env_remove("CLUST_PURO_TRIALS")
        .args(["run", "main.cl", "--release", "--overflow-checks=on"])
        .output()
        .unwrap()
}

const COMPOSE: &str = include_str!("../../../performance/universality/composition.cl");

#[test]
fn native_default_selects_a84_and_preserves_explicit_controls() {
    let p = Project::new(COMPOSE);
    let compile = |stage: Option<&str>, mode: Option<&str>, flags: &[&str]| {
        let mut cmd = Command::new(env!("CARGO_BIN_EXE_clust"));
        cmd.current_dir(&p.0)
            .env_remove("CLUST_SEMANTIC")
            .env_remove("CLUST_SEMANTIC_CACHE")
            .env_remove("CLUST_PURO")
            .env_remove("CLUST_PURO_TRIALS")
            .env("CLUST_PURO_EXPLAIN", "1")
            .args(["emit-llvm", "main.cl"])
            .args(flags);
        if let Some(value) = stage {
            cmd.env("CLUST_SEMANTIC", value);
        }
        if let Some(value) = mode {
            cmd.env("CLUST_PURO", value);
        }
        let out = cmd.output().unwrap();
        let log = String::from_utf8_lossy(&out.stderr);
        assert!(
            out.status.success() && !log.contains("emission fallback"),
            "{log}"
        );
        out
    };
    for flags in [&[][..], &["--release"][..]] {
        let default = compile(None, None, flags);
        let trace = String::from_utf8_lossy(&default.stderr);
        assert!(
            trace.contains("SEAL A8.3 m0::both disjoint regions verified"),
            "{trace}"
        );
        assert!(
            trace.contains("ARCO A8.4 m0::both estimated-extra-bytes="),
            "{trace}"
        );
        assert!(!trace.contains("cache="));
        assert!(default == compile(Some("a8.4"), Some("optimize"), flags));
        assert!(default == compile(Some(""), None, flags));
        let previous = compile(Some("off"), None, flags);
        assert!(previous.stdout != default.stdout);
        assert!(!String::from_utf8_lossy(&previous.stderr).contains("LIRA "));
        let baseline = compile(None, Some("off"), flags);
        assert!(baseline.stderr.is_empty());
        assert!(baseline.stdout == compile(None, Some("analyze"), flags).stdout);
    }
    let coli = compile(None, Some("optimize"), &["--coli-only"]);
    assert!(coli == compile(Some("off"), Some("off"), &[]));
    assert!(!p.0.join("lira-a84-v1.bin").exists());
}

#[test]
fn default_build_and_run_use_a84_without_a_selector() {
    let reduction = COMPOSE.split_once("pub extern").unwrap().0;
    let p = Project::new(&format!(
        "{reduction}\nfn main():i32 {{ let v:Array<u16>=[2,3]; assert(both(v)==19); return 0; }}"
    ));
    for action in ["build", "run"] {
        let out = Command::new(env!("CARGO_BIN_EXE_clust"))
            .current_dir(&p.0)
            .env_remove("CLUST_PURO")
            .env_remove("CLUST_SEMANTIC")
            .env_remove("CLUST_SEMANTIC_CACHE")
            .env("CLUST_PURO_EXPLAIN", "1")
            .args([action, "main.cl", "--release"])
            .output()
            .unwrap();
        let trace = String::from_utf8_lossy(&out.stderr);
        assert!(out.status.success(), "{action}: {trace}");
        assert!(
            trace.contains("ARCO A8.4 m0::both estimated-extra-bytes="),
            "{trace}"
        );
        assert!(!trace.contains("emission fallback"));
    }
}

#[test]
fn composition_scopes_repeated_sums_and_keeps_each_continuation() {
    let source = COMPOSE.split("pub extern").next().unwrap();
    let main = r#"
        fn main(): i32 {
            var a: Array<u16> = [];
            assert(both(a)==0);
            a.push(17);
            assert(both(a)==61);
            a.push(3);
            assert(both(a)==64);
            while a.len() < 33 { a.push(1); }
            assert(both(a)==219);
            return 0;
        }"#;
    let project = Project::new(&format!("{source}{main}"));
    let old = plan(&project, "a8.2");
    assert!(!old.contains("SEM V3 "), "{old}");
    let report = plan(&project, "a8.3");
    assert_eq!(report.matches("SEM V3 ").count(), 2, "{report}");
    assert!(report.contains("SEAL A8.3 ") && report.contains("composed fragments=2"));
    let llvm = emit(&project, "a8.3", "optimize");
    let text = String::from_utf8(llvm.stdout).unwrap();
    assert!(text.contains("%region") && !text.contains("%^"));
    for stage in ["a8.2", "a8.3", "a8.4"] {
        let run = composed_run(&project, stage);
        assert!(
            run.status.success(),
            "{}",
            String::from_utf8_lossy(&run.stderr)
        );
    }
    assert_eq!(
        emit(&project, "a8.3", "analyze").stdout,
        emit(&project, "off", "off").stdout
    );
}

#[test]
fn composition_binds_each_nested_field_and_its_own_width() {
    let rows = OBSERVATIONS.split_once("struct Bucket").unwrap().0;
    let loops = COMPOSE
        .split_once("pub extern")
        .unwrap()
        .0
        .replace("Array<u16>", "Array<Row>")
        .replace("input.at(i)", "input.at(i).amount.code")
        .replace("input.at(j)", "input.at(j).amount.units");
    let main = r#"
        fn main(): i32 {
            var data: Array<Row> = [];
            data.push(Row.new(11, 1000000));
            data.push(Row.new(33, 192));
            assert(data.at(0).key == 11);
            assert(both(data) == 2000402);
            return 0;
        }"#;
    let p = Project::new(&format!("{rows}{loops}{main}"));
    let report = plan(&p, "a8.3");
    assert!(report.contains("composed fragments=2"), "{report}");
    let llvm = String::from_utf8(emit(&p, "a8.3", "optimize").stdout).unwrap();
    for bound in ["281479271743489", "4294967297"] {
        assert!(llvm
            .lines()
            .any(|l| l.contains("typed.safe = icmp ule") && l.ends_with(bound)));
    }
    // Without a key observer PURO packs just the two fields. The typed
    // schedule requires the original row layout and must defer to PURO.
    let packed = Project::new(&format!(
        "{rows}{loops}{}",
        main.replace("assert(data.at(0).key == 11);", "")
    ));
    let report = plan(&packed, "a8.3");
    assert!(report.contains("connected field mask"), "{report}");
    assert!(!report.contains("SEM V3 m0::both"), "{report}");
    for project in [&p, &packed] {
        let run = composed_run(project, "a8.3");
        assert!(
            run.status.success(),
            "{}",
            String::from_utf8_lossy(&run.stderr)
        );
    }
}

#[test]
fn composition_rechecks_each_read_and_preserves_a_rejected_neighbor() {
    for changed in [
        COMPOSE.replace(
            "left += input.at(i) as u64",
            "left += (input.at(i) as u64) + 1",
        ),
        COMPOSE.replace("j += 1", "j += 2"),
        COMPOSE.replace("right += input.at(j)", "right += input.at(i)"),
    ] {
        let p = Project::new(&changed);
        let report = plan(&p, "a8.3");
        assert_eq!(report.matches("SEM V3 ").count(), 1, "{report}");
        assert!(!report.contains("composed fragments="));
    }
    let p = Project::new(&kernel("world").replace("return total;", "return total + 1;"));
    // Both the legacy walk and the local entry search find this preheader.
    let report = plan(&p, "a8.3");
    assert_eq!(report.matches("SEM S1 ").count(), 1, "{report}");
    assert_eq!(
        emit(&p, "a8.3", "optimize").stdout,
        emit(&p, "a8.2", "optimize").stdout
    );
}

#[test]
fn composition_preserves_fault_order_and_resource_cleanup_between_scans() {
    let template = record_source().replace("pub extern \"C\" fn logs", "fn logs");
    let (_, tail) = template.split_once("var start: usize").unwrap();
    let (scan, _) = tail.split_once("return count;").unwrap();
    let second = format!("var start: usize{scan}")
        .replace("start", "cursor")
        .replace("count", "hits")
        .replace("end", "stop")
        .replace("cursor, 10)", "cursor, 59)");
    let resource =
        "class Marker { pub id:i32; new(n:i32){ self.id=n; } drop(){ print(self.id); } }";
    for (guard, trace, ok) in [("", "123", true), ("assert(count == 0);", "13", false)] {
        let suffix = format!(
            "let owner = Marker.new(3); print(1); {guard} {second} print(2); return count + hits;"
        );
        let scans = template.replace("return count;", &suffix);
        let p = Project::new(&format!(
            "{scans}\n{resource}\nfn main():i32 {{ let data:Array<u8> = [69,82,82,79,82,59,69,82,82,79,82]; assert(logs(data)==3); return 0; }}"
        ));
        let report = plan(&p, "a8.3");
        assert_eq!(report.matches("SEM S2 ").count(), 2, "{report}");
        for mode in ["a8.2", "a8.3", "a8.4"] {
            let run = composed_run(&p, mode);
            let log = String::from_utf8_lossy(&run.stderr);
            assert_eq!(run.status.success(), ok, "{mode}: {log}");
            assert_eq!(String::from_utf8_lossy(&run.stdout), trace, "{mode}: {log}");
            if !ok {
                assert!(log.contains("Clust panic"), "{log}");
            }
        }
    }
}

fn cached_emit(p: &Project, source: &str, stage: &str) -> Output {
    fs::write(p.0.join("main.cl"), source).unwrap();
    Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&p.0)
        .env("CLUST_SEMANTIC", stage)
        .env("CLUST_SEMANTIC_CACHE", &p.0)
        .env("CLUST_PURO", "optimize")
        .env("CLUST_PURO_EXPLAIN", "1")
        .env_remove("CLUST_PURO_TRIALS")
        .args(["emit-llvm", "main.cl", "--release", "--overflow-checks=on"])
        .output()
        .unwrap()
}

fn cached_plan(p: &Project, source: &str, event: &str) -> String {
    let output = cached_emit(p, source, "a8.4");
    let log = String::from_utf8(output.stderr).unwrap();
    assert!(
        output.status.success() && log.contains(event),
        "{event}\n{log}"
    );
    assert!(!log.contains("emission fallback"));
    assert_eq!(output.stdout, emit(p, "a8.4", "optimize").stdout);
    log
}

#[test]
fn reuse_invalidates_control_types_and_abi_but_rechecks_unchanged_fragments() {
    let p = Project::new(COMPOSE);
    let miss = "m0::both cache=miss";
    let hit = "m0::both cache=hit";
    cached_plan(&p, COMPOSE, miss);
    // The local for the array literal in folded has a generated name that
    // contains a source offset. A preceding edit must not change its key.
    let shifted = format!("// Earlier comment\n{COMPOSE}");
    let reused = cached_plan(&p, &shifted, "m0::folded cache=hit");
    assert!(reused.contains(hit));
    assert!(reused.contains("LIRA A8.4 reuse hits=2 misses=0"));
    let edit = COMPOSE.replace("return both(items);", "return both(items) + 1;");
    let plan = cached_plan(&p, &edit, hit);
    assert!(plan.contains("m0::folded cache=miss"));
    assert!(plan.contains("SEAL A8.3 m0::both disjoint regions verified"));
    assert!(plan.contains("ARCO A8.4 m0::both estimated-extra-bytes="));
    cached_plan(&p, &COMPOSE.replace("if left == 17", "if left != 17"), miss);
    cached_plan(&p, &COMPOSE.replace("u16", "u32"), miss);
    cached_plan(&p, &COMPOSE.replace("fn folded(", "fn renamed("), miss);
    let invalid = COMPOSE.replace("j += 1", "j += 2");
    let log = cached_plan(&p, &invalid, miss);
    assert_eq!(log.matches("SEM V3 m0::both").count(), 1);
    assert!(!cached_plan(&p, &invalid, hit).contains("composed fragments="));
}

#[test]
fn reuse_tracks_transitive_helper_changes_and_rejects_broken_snapshots() {
    let source = record_source();
    let p = Project::new(&source);
    let path = p.0.join("lira-a84-v1.bin");
    assert!(cached_emit(&p, &source, "a8.3").status.success());
    assert!(!path.exists());
    let miss = "m0::logs cache=miss";
    let hit = "m0::logs cache=hit";
    assert!(cached_plan(&p, &source, miss).contains("SEM S2 m0::logs"));
    cached_plan(&p, &source, hit);
    let changed = source.replace("if match_text(", "assert(i != 19); if match_text(");
    assert_ne!(source, changed);
    assert!(!cached_plan(&p, &changed, miss).contains("SEM S2 m0::logs"));
    let bytes = fs::read(&path).unwrap();
    let invalid = source.replace("return count;", "return missing;");
    assert!(!cached_emit(&p, &invalid, "a8.4").status.success());
    assert_eq!(fs::read(&path).unwrap(), bytes);
    // Simulate an over-eager discovery pass with a valid snapshot. Even
    // nominating every family cannot erase the new assertion in the helper.
    let mut proposals = bytes.clone();
    let (entries, tail) = proposals[8..].as_chunks_mut::<10>();
    assert!(tail.is_empty());
    for entry in entries {
        entry[8] = 63;
        entry[9] = 15;
    }
    let checksum = proposals[8..].iter().fold(0x314152494c_u64, |sum, &byte| {
        (sum ^ u64::from(byte)).wrapping_mul(1099511628211)
    });
    proposals[..8].copy_from_slice(&checksum.to_ne_bytes());
    fs::write(&path, proposals).unwrap();
    assert!(!cached_plan(&p, &changed, hit).contains("SEM S2 m0::logs"));
    for mut damaged in [bytes, vec![0; 9], vec![255; 4096]] {
        damaged[0] ^= 1;
        fs::write(&path, damaged).unwrap();
        cached_plan(&p, &source, miss);
        cached_plan(&p, &source, hit);
    }
}

#[test]
fn reuse_growth_limit_retains_checked_loops_and_all_outputs() {
    let mut body = COMPOSE.split_once("pub extern").unwrap().0.to_owned();
    for k in 2..6 {
        body = body.replace(
            "return left +",
            &format!(
                "var n{k}:usize=0; var sum{k}:u64=0;
                 while n{k}<input.len() {{ sum{k}+=input.at(n{k}) as u64; n{k}+=1; }}
                 return left + sum{k} +"
            ),
        );
    }
    let source = format!(
        "{body}
        fn main():i32 {{
            var data:Array<u16>=[];
            assert(both(data)==0);
            data.push(17);
            assert(both(data)==61);
            while data.len()<257 {{data.push(1);}}
            assert(both(data)==2425);
            return 0;
        }}"
    );
    let p = Project::new(&source);
    assert_eq!(plan(&p, "a8.3").matches("SEM V3 m0::both").count(), 6);
    let log = cached_plan(&p, &source, "m0::both cache=miss");
    assert_eq!(log.matches("SEM V3 m0::both").count(), 6);
    assert!(log.contains("deferred=0"), "{log}");
    if cfg!(target_arch = "aarch64") {
        assert!(
            log.contains("estimated-extra-bytes=320 budget=1792"),
            "{log}"
        );
        let bytes = emit(&p, "a8.4", "optimize").stdout;
        let ir = String::from_utf8(bytes).unwrap();
        assert_eq!(
            ir.matches("define internal fastcc i64 @clust.a84.sum.")
                .count(),
            1
        );
        assert_eq!(ir.matches("call fastcc i64 @clust.a84.sum.").count(), 6);
    }
    for stage in ["a8.3", "a8.4"] {
        let run = composed_run(&p, stage);
        assert!(
            run.status.success(),
            "{}",
            String::from_utf8_lossy(&run.stderr)
        );
    }
}

#[test]
fn growth_budget_skips_a_new_kernel_but_allows_a_later_reuse() {
    // Five different offsets fit. A sixth exceeds the budget, but a call
    // to the first kernel still fits after that original loop.
    let mut source = String::from("struct Row {");
    for k in 0..7 {
        source.push_str(&format!("pub f{k}:u32;"));
    }
    source.push_str("new() {");
    for k in 0..7 {
        source.push_str(&format!("self.f{k}={};", k + 1));
    }
    source.push_str("}} fn combine(data:Array<Row>):u64 {");
    for (k, field) in [0, 1, 2, 3, 4, 5, 0].into_iter().enumerate() {
        source.push_str(&format!(
            "var i{k}:usize=0; var s{k}:u64=0;
             while i{k}<data.len() {{ s{k}+=data.at(i{k}).f{field} as u64; i{k}+=1; }}\n"
        ));
    }
    source.push_str(
        "return s0+s1+s2+s3+s4+s5+s6; }
         fn main():i32 {
            var data:Array<Row>=[];
            data.push(Row.new());
            assert(data.at(0).f6==7);
            assert(combine(data)==22);
            return 0;
         }",
    );
    let p = Project::new(&source);
    assert_eq!(plan(&p, "a8.3").matches("SEM V3 m0::combine").count(), 7);
    let log = cached_plan(&p, &source, "m0::combine cache=miss");
    assert!(
        log.contains("estimated-extra-bytes=1728 budget=1792 deferred=1"),
        "{log}"
    );
    let calls: Vec<_> = log
        .lines()
        .filter(|s| s.contains("outlined sum kernel="))
        .collect();
    assert_eq!(calls.len(), 6);
    assert_eq!(calls.first(), calls.last());
    let run = composed_run(&p, "a8.4");
    assert!(
        run.status.success(),
        "{}",
        String::from_utf8_lossy(&run.stderr)
    );
}

#[test]
fn reuse_outlined_fields_do_not_conflate_different_offsets_or_widths() {
    let rows = OBSERVATIONS.split_once("struct Bucket").unwrap().0;
    let mut body = String::from("fn combine(data:Array<Row>):u64 {");
    let mut result = Vec::new();
    for k in 0..7 {
        let field = if k % 2 == 0 { "code" } else { "units" };
        body.push_str(&format!(
            "
            var i{k}:usize=0; var s{k}:u64=0;
            while i{k}<data.len() {{
                s{k}+=data.at(i{k}).amount.{field} as u64;
                i{k}+=1;
            }}"
        ));
        result.push(format!("s{k}"));
    }
    let source = format!(
        "{rows}{body} return {}; }}
        fn main():i32 {{
            var data:Array<Row>=[];
            data.push(Row.new(11,1000000));
            data.push(Row.new(33,192));
            assert(data.at(0).key==11);
            assert(combine(data)==3000632);
            return 0;
        }}",
        result.join("+")
    );
    let p = Project::new(&source);
    let log = cached_plan(&p, &source, "m0::combine cache=miss");
    assert_eq!(log.matches("outlined sum kernel=").count(), 7, "{log}");
    let ir = String::from_utf8(emit(&p, "a8.4", "optimize").stdout).unwrap();
    assert_eq!(
        ir.matches("define internal fastcc i64 @clust.a84.sum.")
            .count(),
        2
    );
    let run = composed_run(&p, "a8.4");
    assert!(
        run.status.success(),
        "{}",
        String::from_utf8_lossy(&run.stderr)
    );
}
