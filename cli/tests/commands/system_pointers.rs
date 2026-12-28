use super::Project;
use std::{fs, process::Command};

fn run_all_modes(source: &str) {
    let project = Project::new(source);
    for flags in [
        &[][..],
        &["--release"],
        &["--coli-only"],
        &["--release", "--coli-only"],
    ] {
        let mut args = vec!["run", "main.cl"];
        args.extend_from_slice(flags);
        let output = project.run(&args);
        assert_eq!(
            output.status.code(),
            Some(42),
            "{args:?} {source}: {}",
            String::from_utf8_lossy(&output.stderr)
        );
    }
}

#[test]
fn addresses_use_original_places_and_element_stride() {
    run_all_modes(
        r#"
        fn main(): i32 {
            var values: {i32; 3} = {10, 20, 30};
            unsafe* {
                let p: var *i32 = &var values[0];
                let i: usize = 2;
                let q = p + i;
                *(q - 1) = 41;
                *(p + 1) = *(p + 1) + 1;
                let r = p as *i32;
                assert(r == &values[0]);
                assert(r != &values[2]);
                assert(*(r + 1) == 42);
                assert(*q == 30);
            }
            return values[1];
        }
    "#,
    );
}

#[test]
fn heap_pointer_round_trip_and_alias_visible_after_store() {
    run_all_modes(
        r#"
        extern "C" fn malloc(size: usize): var *u8;
        extern "C" fn free(data: var *u8);
        fn main(): i32 {
            unsafe* {
                let data = malloc(8);
                if (data as usize) == 0 { return 1; }
                let p = data as var *i32;
                let address = p as usize;
                let alias = address as var *i32;
                *p = 31;
                *(alias + 1) = 11;
                let total = *alias + *(p + 1);
                free(data);
                return total;
            }
        }
    "#,
    );
}

#[test]
fn scalar_access_preserves_mutable_parameters_and_normal_arithmetic() {
    run_all_modes(
        r#"
        fn bump(var value: i32) {
            unsafe* {
                let p = &var value;
                *p = *p + 1;
            }
        }
        fn main(): i32 {
            var x = 20;
            bump(x);
            return x * 2;
        }
    "#,
    );
}

#[test]
fn raw_operations_require_local_permission_and_a_valid_scalar_type() {
    for (source, message) in [
        ("fn main() { let x = 1; let p = &x; }", "E0500"),
        ("fn main() { var x = 1; *x = 2; }", "E0500"),
        ("fn f(p: *i32): i32 { return *p; } fn main() {}", "E0500"),
        ("fn f(p: *i32): usize { return p as usize; } fn main() {}", "E0500"),
        ("fn f(p: *i32): *i32 { return p + 1; } fn main() {}", "E0500"),
        ("fn f(p: *i32): bool { return p == p; } fn main() {}", "E0500"),
        ("fn main():i32 { let x = 1; unsafe* { let p: *i32 = &x; let f = () => i32 { return *p; }; return f(); } }", "E0500"),
        ("fn main() { unsafe* { let p = &1; } }", "E0502"),
        ("fn main() { unsafe* { let x = 1; let v = *x; } }", "E0502"),
        ("fn main() { let x = 1; unsafe* { let p = &var x; } }", "E0317"),
        ("fn main() { var x = 1; unsafe* { let p = &x; *p = 2; } }", "read-only pointer"),
        ("fn main() { let x = 1; unsafe* { let p = &x as var *i32; } }", "cannot upgrade"),
        ("fn main() { var x = 1; unsafe* { let p = &var x; *p = false; } }", "E0320"),
        ("fn main() { var x = 1; unsafe* { let p = &var x; *p += 1; } }", "simple assignment"),
        ("fn main() { let x = 1; unsafe* { let p = &x; let y = p + p; } }", "E0320"),
        ("fn main(): async i32 { let x = 1; unsafe* { let p = &x; yieldNow(); return *p; } }", "E0950"),
        ("fn main(): async i32 { let x = 1; unsafe* { let t = (&x, 1); yieldNow(); return *t.0; } }", "E0950"),
        ("class Box { pub p: *i32; new(p: *i32) { self.p = p; } } fn main(): async i32 { let x = 1; unsafe* { let b = Box.new(&x); yieldNow(); return *b.p; } }", "E0950"),
    ] {
        let project = Project::new(source);
        let output = project.run(&["check", "main.cl"]);
        let error = String::from_utf8_lossy(&output.stderr);
        assert!(output.status.code() == Some(1) && error.contains(message), "{source}: {error}");
    }
}

#[test]
fn c_host_uses_clust_worker_packet_without_rust_runtime() {
    let source = include_str!("../../../runtime/clust/worker_packet.cl");
    let project = Project::new(&format!(
        r#"{source}
        pub extern "C" fn store(p: var *i32): *i32 {{
            unsafe* {{ *p = 42; return p as *i32; }}
        }}
    "#
    ));
    let build = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_RUNTIME_LIB", project.0.join("missing-runtime.a"))
        .args([
            "build",
            "main.cl",
            "--release",
            "--emit=staticlib",
            "-o",
            "packet.a",
        ])
        .output()
        .unwrap();
    assert!(
        build.status.success(),
        "{}",
        String::from_utf8_lossy(&build.stderr)
    );
    fs::write(
        project.0.join("host.c"),
        r#"
        #include <stdint.h>
        #include <stdlib.h>
        extern uint8_t *clust_worker_packet_v1(size_t);
        extern const int32_t *store(int32_t *);
        int main(void) {
            for (size_t size = 0; size <= 4096; size += 64) {
                uint8_t *p = clust_worker_packet_v1(size);
                if (!p) return 1;
                for (size_t i = 0; i < (size ? size : 1); ++i) {
                    if (p[i]) return 2;
                    p[i] = 1;
                }
                free(p);
            }
            int32_t x = 0;
            return store(&x) == &x && x == 42 ? 0 : 3;
        }
    "#,
    )
    .unwrap();
    let link = Command::new("cc")
        .current_dir(&project.0)
        .args(["host.c", "packet.a", "-o", "host"])
        .output()
        .unwrap();
    assert!(
        link.status.success(),
        "{}",
        String::from_utf8_lossy(&link.stderr)
    );
    assert!(Command::new(project.0.join("host"))
        .status()
        .unwrap()
        .success());
}

#[test]
fn raw_addresses_keep_projection_bounds_checks() {
    let project = Project::new(
        r#"
        fn index(): usize { return 2; }
        fn main(): i32 {
            var values: {i32; 2} = {10, 20};
            unsafe* { let p = &var values[index()]; }
            return 0;
        }
    "#,
    );
    let output = project.run(&["run", "main.cl", "--release"]);
    assert_eq!(output.status.code(), Some(101));
    assert!(String::from_utf8_lossy(&output.stderr).contains("Clust panic"));
}

#[test]
fn stores_invalidate_constants_and_mutate_the_original_field() {
    run_all_modes(
        r#"
        class Number {
            pub value: i32
            new() { self.value = 6; }
        }
        fn main(): i32 {
            var box = Number.new();
            var flag = true;
            unsafe* {
                let p = &var box.value;
                *p = 7 * *p;
                let b = &var flag;
                *b = false;
            }
            if flag { return 1; }
            return box.value;
        }
    "#,
    );
}

#[test]
fn raw_store_evaluates_its_address_once_before_the_value() {
    run_all_modes(
        r#"
        fn offset(var calls: usize): usize {
            calls += 1;
            return 0;
        }
        fn main(): i32 {
            var calls: usize = 0;
            var x = 1;
            unsafe* {
                let p = &var x;
                *(p + offset(calls)) = 41 + (calls as i32);
            }
            assert(calls == 1);
            return x;
        }
    "#,
    );
}
