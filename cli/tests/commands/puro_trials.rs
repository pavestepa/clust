use super::*;

const ALL: &str = "t1,t2,t3,t4,t5";

const DEFAULT_RULES: &str = "t1,t2,t3,t4";

fn compiler(p: &Project) -> Command {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_clust"));
    cmd.current_dir(&p.0)
        .env("CLUST_RUSTC", "/missing")
        .env("CLUST_CARGO", "/missing")
        .env_remove("CLUST_PURO")
        .env_remove("CLUST_PURO_TRIALS")
        .env_remove("CLUST_PURO_EXPLAIN");
    cmd
}

fn invoke(p: &Project, action: &str, mode: &str, trials: &str) -> Output {
    compiler(p)
        .env("CLUST_PURO", mode)
        .env("CLUST_PURO_TRIALS", trials)
        .args([action, "main.cl", "--release", "--overflow-checks=on"])
        .output()
        .unwrap()
}

fn successful_ir(output: Output) -> String {
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout).unwrap()
}

fn ir(p: &Project, mode: &str, trials: &str) -> String {
    successful_ir(invoke(p, "emit-llvm", mode, trials))
}

fn default_ir(p: &Project) -> String {
    let actual = successful_ir(
        compiler(p)
            .args(["emit-llvm", "main.cl", "--release", "--overflow-checks=on"])
            .output()
            .unwrap(),
    );
    assert!(actual == ir(p, "optimize", DEFAULT_RULES));
    actual
}

fn compare(p: &Project, trials: &str, code: i32) {
    let reference = invoke(p, "run", "optimize", "");
    assert_eq!(
        reference.status.code(),
        Some(code),
        "{}",
        String::from_utf8_lossy(&reference.stderr)
    );
    let candidate = invoke(p, "run", "optimize", trials);
    assert_eq!(
        candidate.status,
        reference.status,
        "{}",
        String::from_utf8_lossy(&candidate.stderr)
    );
    assert_eq!(candidate.stdout, reference.stdout);
    assert_eq!(candidate.stderr, reference.stderr);
}

const REDUCTION: &str = r#"
    fn checksum(input:Array<u8>):u64 {
        var sum:u64 = 0;
        var i:usize = 0;
        while i < input.len() { sum += input.at(i) as u64; i += 1; }
        return sum;
    }
    fn main():i32 {
        var bytes:Array<u8> = [];
        var n:usize = 0;
        while n <= 49 {
            assert(checksum(bytes) == (n as u64) * 255);
            bytes.push(255);
            n += 1;
        }
        return 0;
    }"#;

#[test]
fn default_byte_reduction_respects_compiler_and_planning_modes() {
    let p = Project::new(REDUCTION);
    let code = default_ir(&p);
    assert!(code.contains("%sum.bound"));
    assert!(code.contains("@llvm.vector.reduce.add.v16i16"));
    assert!(code == ir(&p, "optimize", "t3"));
    let disabled = ir(&p, "off", "");
    for mode in ["off", "analyze"] {
        let output = compiler(&p)
            .env("CLUST_PURO", mode)
            .args(["emit-llvm", "main.cl", "--release", "--overflow-checks=on"])
            .output()
            .unwrap();
        assert!(successful_ir(output) == disabled);
    }
    for option in ["--coli-only", "--by-rust-compile"] {
        let output = compiler(&p)
            .args([
                "emit-llvm",
                "main.cl",
                "--release",
                "--overflow-checks=on",
                option,
            ])
            .output()
            .unwrap();
        assert!(successful_ir(output) == disabled);
    }
}

#[test]
fn guarded_sum_handles_zero_chunks_and_all_vector_tails() {
    let p = Project::new(REDUCTION);
    let scalar = ir(&p, "optimize", "t1");
    assert!(scalar.contains("%sum.bound"));
    assert!(!scalar.contains("@llvm.vector.reduce.add"));
    assert!(ir(&p, "optimize", "t3").contains("@llvm.vector.reduce.add.v16i16"));
    compare(&p, "t1", 0);
    compare(&p, ALL, 0);
}

#[test]
fn reduction_guard_keeps_original_overflow_and_rejects_strides() {
    let source = REDUCTION
        .replace("sum:u64 = 0", "sum:u64 = 18446744073709551615")
        .replace(
            "assert(checksum(bytes) == (n as u64) * 255);",
            "let value = checksum(bytes);",
        );
    let p = Project::new(&source);
    assert!(ir(&p, "optimize", ALL).contains("%sum.bound"));
    compare(&p, ALL, 101);
    let strided = Project::new(&REDUCTION.replace("i += 1", "i += 2"));
    assert!(!ir(&strided, "optimize", ALL).contains("%sum.bound"));
}

#[test]
fn trials_require_optimize_mode_and_a_valid_list() {
    let p = Project::new(REDUCTION);
    for mode in ["off", "analyze"] {
        assert_eq!(ir(&p, mode, ""), ir(&p, mode, ALL));
    }
    let baseline = ir(&p, "optimize", "");
    assert!(!baseline.contains("%sum.bound"));
    for flags in ["t1,t6", "t3,", "t3, t5", "t1t2"] {
        assert_eq!(ir(&p, "optimize", flags), baseline);
    }
}

#[test]
fn initial_capacity_matches_push_and_invalid_slices_keep_the_fault() {
    let source = r#"
        use core.bytes.append_range;
        fn main():i32 {
            var a:Array<u8> = [2,3,4,5,6,7,8,9,10];
            var b:Array<u8> = [];
            append_range(b,a,9,0);
            assert(b.capacity() == 0);
            append_range(b,a,1,7);
            assert(b.capacity() == 8);
            append_range(b,a,0,2);
            assert(b.capacity() == 16);
            assert(b.at(0) == 3 && b.at(8) == 3);
            return 0;
        }"#;
    let p = Project::new(source);
    assert!(default_ir(&p).contains("bulk.allocate:"));
    assert!(!ir(&p, "optimize", "").contains("bulk.allocate:"));
    compare(&p, "t2", 0);
    let bad = Project::new(&source.replace("a,1,7", "a,3,7"));
    compare(&bad, ALL, 101);
}

#[cfg(all(target_arch = "aarch64", target_endian = "little"))]
#[test]
fn packed_read_proves_every_lane_and_preserves_a_truncated_field_fault() {
    let source = r#"
        fn read(input:Array<u8>, i:usize):usize {
            let p = i * 2;
            return (input.at(p) as usize) + (input.at(p + 1) as usize) * 256;
        }
        fn main():i32 {
            var bytes:Array<u8> = [0,1,2,255,4];
            assert(read(bytes,1) == 65282);
            return 0;
        }"#;
    let p = Project::new(source);
    assert!(default_ir(&p).contains("%field.raw = load i16"));
    assert!(!ir(&p, "optimize", "").contains("%field.raw"));
    compare(&p, "t4", 0);
    for bad in ["2", "18446744073709551615"] {
        compare(
            &Project::new(&source.replace("bytes,1", &format!("bytes,{bad}"))),
            "t4",
            101,
        );
    }
    for broken in [
        source.replace("* 256", "* 255"),
        source.replace("p + 1", "p + 0"),
    ] {
        assert!(!ir(&Project::new(&broken), "optimize", "t4").contains("%field.raw"));
    }
}

#[test]
fn scoped_region_requires_one_bounded_fill_and_no_capacity_observation() {
    let source = r#"
        use core.bytes.append_zeros;
        fn lookup(i:usize):u8 {
            var buf:Array<u8> = [];
            append_zeros(buf,128);
            buf.set(7,4);
            return buf.at(i) + 0;
        }
        fn main():i32 { assert(lookup(7) == 4); return 0; }"#;
    let p = Project::new(source);
    assert!(!default_ir(&p).contains("@llvm.lifetime.start"));
    let code = ir(&p, "optimize", "t5");
    for event in ["start", "end"] {
        assert!(code.contains(&format!("call void @llvm.lifetime.{event}.p0(i64 128")));
    }
    compare(&p, "t5", 0);
    compare(
        &Project::new(&source.replace("lookup(7)", "lookup(128)")),
        "t5",
        101,
    );
    for rejected in [
        source.replace("128", "4097"),
        source.replace("buf.set", "let cap = buf.capacity(); buf.set"),
        source.replace("buf.set", "append_zeros(buf,1); buf.set"),
        source.replace("buf.set", "while i > 0 { append_zeros(buf,1); } buf.set"),
        source.replace(
            "append_zeros(buf,128);",
            "while i > 0 { append_zeros(buf,128); }",
        ),
    ] {
        assert!(!ir(&Project::new(&rejected), "optimize", "t5").contains("@llvm.lifetime.start"));
    }
}

#[test]
fn failed_speculative_growth_retries_the_unmodified_push_loop() {
    let p = Project::new(
        r#"
        use core.bytes.append_range;
        fn main():i32 {
            var a:Array<u8> = [2,3,4,5,6,7,8,9];
            var b:Array<u8> = [];
            append_range(b,a,1,7);
            assert(b.len() == 7 && b.capacity() == 8);
            assert(b.at(0) == 3 && b.at(6) == 9);
            return 0;
        }"#,
    );
    // Reject only the speculative request. The ordinary allocator stays live.
    let original = ir(&p, "optimize", "t2");
    let site = "@realloc(ptr null, i64 %bulk.amount)";
    assert_eq!(original.matches(site).count(), 1);
    let mut code = original.replace(site, "@reject_reserve()");
    code.push_str(
        "\ndeclare i32 @putchar(i32)\ndefine internal ptr @reject_reserve() {\n  call i32 @putchar(i32 88)\n  ret ptr null\n}\n",
    );
    fs::write(p.0.join("fail.ll"), code).unwrap();
    let link = Command::new("clang")
        .current_dir(&p.0)
        .args(["-O2", "-Wno-override-module", "fail.ll", "-o", "run"])
        .output()
        .unwrap();
    assert!(
        link.status.success(),
        "{}",
        String::from_utf8_lossy(&link.stderr)
    );
    let out = Command::new(p.0.join("run")).output().unwrap();
    assert!(out.status.success(), "{out:?}");
    assert_eq!(out.stdout, b"X");
}
