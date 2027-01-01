use super::Project;
use std::{fs, path::PathBuf, process::Command};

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
        ("fn main(): async i32 { let x = 1; unsafe* { let p = &x; yield_now(); return *p; } }", "E0950"),
        ("fn main(): async i32 { let x = 1; unsafe* { let t = (&x, 1); yield_now(); return *t.0; } }", "E0950"),
        ("class Box { pub p: *i32; new(p: *i32) { self.p = p; } } fn main(): async i32 { let x = 1; unsafe* { let b = Box.new(&x); yield_now(); return *b.p; } }", "E0950"),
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
    run_c_host(
        &format!(
            r#"{source}
        pub extern "C" fn store(p: var *i32): *i32 {{
            unsafe* {{ *p = 42; return p as *i32; }}
        }}
    "#
        ),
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
    );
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

#[test]
fn unsafe_function_contracts_apply_to_both_call_forms() {
    run_all_modes(
        r#"
        unsafe fn bump(p: var *i32) {
            unsafe* { *p = *p + 1; }
        }
        fn main(): i32 {
            var x = 40;
            let f: unsafe (var *i32) => () = bump;
            unsafe* {
                bump(&var x);
                f(&var x);
            }
            return x;
        }
    "#,
    );
    run_all_modes(
        r#"
        fn main(): i32 {
            let x = 42;
            unsafe* {
                let p = &x;
                let read = () => i32 { unsafe* { return *p; } };
                return read();
            }
        }
    "#,
    );
    run_all_modes(
        r#"
        fn select(p: *i32): *i32 {
            let x = 1;
            unsafe* {
                var q = &x;
                q = p;
                return q;
            }
        }
        fn main(): i32 {
            var x = 1;
            var y = 41;
            unsafe* {
                var a = &var x;
                let b = &var a;
                *b = &var y;
                *a = *a + 1;
                return *select(a as *i32);
            }
        }
    "#,
    );
}

#[test]
fn plain_record_layout_addresses_and_recursive_pointers() {
    run_all_modes(
        r#"
        #[repr(C)]
        struct Header {
            pub tag: u8
            pub bytes: usize
            pub count: u16
        }
        fn main(): i32 {
            let h = Header { tag: 4, bytes: 42, count: 18 };
            assert(size_of<Header>() == 24);
            assert(align_of<Header>() == 8);
            assert(offset_of<Header>(bytes) == 8);
            return h.bytes as i32;
        }
    "#,
    );
    run_all_modes(
        r#"
        #[repr(C)] struct Node {
            pub x: i32
            pub next: var *Node
        }
        fn main(): i32 {
            unsafe* {
                var node = Node { x: 7, next: (0 as usize) as var *Node };
                let p = &var node;
                (*p).x = 30;
                let f = &var (*p).x;
                *f = *f + 12;
                return (*p).x;
            }
        }
    "#,
    );
    run_all_modes(
        r#"
        fn main(): i32 {
            var x = 42;
            unsafe* {
                let handle = &var x as var *();
                let data = handle as *i32;
                return *data;
            }
        }
    "#,
    );
}

#[test]
fn aligned_storage_handles_empty_overflow_unaligned_and_overlap() {
    run_all_modes(
        r#"
        use core.memory.{allocate,release,zero_bytes,copy_bytes,move_bytes};
        fn main(): i32 {
            unsafe* {
                let empty = allocate(0, 4, 8);
                assert((empty as usize) == 0);
                zero_bytes(empty, 0);
                move_bytes(empty, empty as *u8, 0);
                copy_bytes(empty, empty as *u8, 0);
                release(empty);
                assert((allocate(1, 1, 0) as usize) == 0);
                assert((allocate(1, 1, 3) as usize) == 0);
                assert((allocate(9223372036854775807, 3, 8) as usize) == 0);
                let data = allocate(4, size_of<i32>(), 64);
                if (data as usize) == 0 { return 1; }
                assert((data as usize) % 64 == 0);
                zero_bytes(data, 16);
                assert(*(data + 15) == 0);
                let x = 42;
                var y = 0;
                copy_bytes(data + 1, &x as *u8, 4);
                move_bytes(data + 2, (data + 1) as *u8, 4);
                copy_bytes(&var y as var *u8, (data + 2) as *u8, 4);
                release(data);
                return y;
            }
        }
    "#,
    );
}

#[test]
fn unsafe_contracts_and_plain_memory_reject_invalid_uses() {
    for (source, message) in [
        ("unsafe fn f() {} fn main() { f(); }", "E0500"),
        ("unsafe fn f(p: *i32): i32 { return *p; } fn main() {}", "E0500"),
        ("unsafe fn f() {} fn main() { let g: () => () = f; }", "E0500"),
        ("unsafe fn f() {} fn main() { let g: unsafe () => () = f; g(); }", "E0500"),
        ("unsafe fn f(): i32 { return 1; } fn main(): i32 { unsafe* { let g = () => i32 { return f(); }; return g(); } }", "E0500"),
        ("unsafe fn f(): i32 { return 1; } fn main(): async i32 { unsafe* { let job = spawn(f()); return 0; } }", "E0950"),
        ("fn leak(): *i32 { let n = 1; unsafe* { return &n; } } fn main() {}", "E0506"),
        ("fn leak(): *i32 { let n = 1; unsafe* { let a = &n; let b = a + 0; return b; } } fn main() {}", "E0506"),
        ("#[repr(C)] struct Box { pub p: *i32 } fn leak(): Box { let n = 1; unsafe* { return Box { p: &n }; } } fn main() {}", "E0506"),
        ("fn main(): i32 { unsafe* { var p = (0 as usize) as *i32; if true { let x = 1; p = &x; } return *p; } }", "E0506"),
        ("#[repr(C)] struct R { pub x: u32 } fn f(p: *R) { unsafe* { (*p).x = 1; } } fn main() {}", "E0503"),
        ("#[repr(C)] struct R { pub x: bool } fn main() { let s = size_of<R>(); }", "E0505"),
        ("fn f(p: *()) { unsafe* { let x = *p; } } fn main() {}", "E0502"),
        ("#[repr(C)] struct R { pub x: u32 } fn main() { let o = offset_of<R>(missing); }", "E0351"),
        ("#[repr(C)] struct R { x: u32 } fn main() { let o = offset_of<R>(x); }", "E0352"),
        ("fn test(p: * *i32): *var *i32 { unsafe* { return p as *var *i32; } } fn main() {}", "E0503"),
        ("fn test(p: var *var *i32): var * *i32 { unsafe* { return p as var * *i32; } } fn main() {}", "E0503"),
        ("unsafe fn a(): async i32 { return 1; } fn main() {}", "synchronous"),
        ("unsafe fn main() {}", "main must be safe"),
        ("unsafe fn f():i32 { return 1; } fn apply(g: () => i32):i32 { return g(); } fn main(): i32 { return apply(f); }", "E0500"),
        ("unsafe fn f(): i32 { return 1; } fn main(): i32 { let g = f; return g(); }", "E0500"),
        ("fn leak(): *i32 { let n = 1; unsafe* { let a = &n as usize; return a as *i32; } } fn main() {}", "E0506"),
        ("fn leak(): *i32 { let n = 1; unsafe* { let a = &n; let p = &a; return *p; } } fn main() {}", "E0506"),
        ("fn leak(): *i32 { let n = 1; unsafe* { var a = (0 as usize) as *i32; let p = &var a; *p = &n; return a; } } fn main() {}", "E0506"),
        ("fn passthrough(p: *i32): *i32 { return p; } fn f():*i32 { let x = 2; unsafe* { return passthrough(&x); } } fn main() {}", "E0506"),
        ("fn main():async i32 { let x = 7; unsafe* { let p = &x as usize; yield_now(); return *(p as *i32); } }", "E0950"),
        ("fn main():async i32 { let x = 7; unsafe* { let p = &x; let f = () => i32 { unsafe* { return *p; } }; yield_now(); return f(); } }", "E0950"),
        ("#[repr(C)] struct R { pub p: *i32 } fn main():async i32 { let x = 1; unsafe* { let r = R { p: &x }; yield_now(); return *r.p; } }", "E0950"),
        ("fn main():async i32 { let x = 1; unsafe* { let a: {*i32;2} = {&x, &x}; yield_now(); return *a[0]; } }", "E0950"),
        ("#[repr(C)] struct R { pub p: *i32 } fn take(r: R):i32 { return 1; } fn main():async i32 { let x = 1; unsafe* { let r = R { p: &x }; let t = spawn(take(r)); return 1; } }", "E0950"),
        ("#[repr(C)] struct R { pub x: R } fn main() { let n = size_of<R>(); }", "E0350"),
        ("#[repr(C)] struct R { pub x: u32; pub y: u32 } fn main() { let r = R { x: 1 }; }", "every struct field"),
        ("class Owned { new() {} drop() {} } fn test<T: Plain>(): usize { return size_of<T>(); } fn main() { let n = test<Owned>(); }", "E0373"),
        ("fn test<T: Copy>(): usize { return size_of<T>(); } fn main() { let n = test<i32>(); }", "E0373"),
        ("use core.memory.PlainBuffer; class Owned { new() {} drop() {} } fn main() { let x = PlainBuffer<Owned>.new(1); }", "E0373"),
        ("unsafe fn identity<T: Plain>(p: *T): T { unsafe* { return *p; } } fn test(p:*i32): i32 { return identity<i32>(p); } fn main() {}", "E0500"),
        ("fn main() { let n = size_of<{u8;0}>(); }", "E0505"),
        ("fn put(dest: var * *i32) { let x = 1; unsafe* { *dest = &x; } } fn main() {}", "E0506"),
    ] {
        let project = Project::new(source);
        let output = project.run(&["check", "main.cl"]);
        let error = String::from_utf8_lossy(&output.stderr);
        assert!(output.status.code() == Some(1) && error.contains(message), "{source}: {error}");
    }
}

#[test]
fn c_and_clust_agree_on_record_fields_stride_and_layout() {
    run_c_host(
        include_str!("../fixtures/system/layout.cl"),
        include_str!("../fixtures/system/layout.c"),
    );
}

fn run_c_host(source: &str, host: &str) {
    run_host_mode(source, host, Host::Plain, "a8.4", &[]);
}

#[derive(Clone, Copy)]
enum Host {
    Plain,
    Posix,
    Threads,
    Scheduler,
}

fn run_host_mode(source: &str, host: &str, support: Host, semantic: &str, flags: &[&str]) {
    let project = Project::new(source);
    let build = Command::new(env!("CARGO_BIN_EXE_clust"))
        .env("CLUST_SEMANTIC", semantic)
        .current_dir(&project.0)
        .env("CLUST_RUNTIME_LIB", project.0.join("missing-runtime.a"))
        .args([
            "build",
            "main.cl",
            "--release",
            "--emit=staticlib",
            "-o",
            "exports.a",
        ])
        .args(flags)
        .output()
        .unwrap();
    assert!(
        build.status.success(),
        "{}",
        String::from_utf8_lossy(&build.stderr)
    );
    fs::write(project.0.join("host.c"), host).unwrap();
    let mut cc = Command::new("cc");
    cc.current_dir(&project.0).args(["-std=c11", "host.c"]);
    let runtime_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../runtime/clust");
    if !matches!(support, Host::Plain) {
        cc.args(["-pthread", "-Wall", "-Wextra", "-Werror", "-I"])
            .arg(&runtime_dir);
    }
    if matches!(support, Host::Posix) {
        cc.arg(runtime_dir.join("posix.c"));
    }
    cc.arg("exports.a");
    if matches!(support, Host::Scheduler) {
        let runtime = std::env::var_os("CLUST_RUNTIME_LIB")
            .map(PathBuf::from)
            .unwrap_or_else(|| {
                PathBuf::from(env!("CARGO_BIN_EXE_clust")).with_file_name("libclust_runtime.a")
            });
        cc.arg(
            runtime
                .canonicalize()
                .expect("build clust-runtime before the scheduler test"),
        )
        .args(["-ldl", "-lm"]);
        #[cfg(target_os = "macos")]
        cc.arg("-liconv");
    }
    let link = cc.args(["-o", "host"]).output().unwrap();
    assert!(
        link.status.success(),
        "{}",
        String::from_utf8_lossy(&link.stderr)
    );
    let result = Command::new(project.0.join("host")).output().unwrap();
    assert!(result.status.success(), "{semantic} {flags:?}: {result:?}");
}

#[test]
fn plain_buffer_releases_only_successful_allocations_once() {
    // Replace only the two ABI symbol names to inject failure deterministically.
    let mut source = include_str!("../../../stdlib/memory.cl")
        .replace("posix_memalign", "tracked_alloc")
        .replace("free(", "tracked_release(");
    source.push_str(
        r#"
        pub extern "C" fn exercise(mode: i32): i32 {
            var values = PlainBuffer<i32>.new(4);
            if values.capacity() == 0 {
                if values.push(42) { return 1; }
                return 2;
            }
            if !values.push(41) { return 3; }
            if mode == 0 { return 41; }
            if !values.push(42) { return 4; }
            let value = match values.pop() {
                Option.Some(item) => item,
                Option.None => 0,
            };
            values.close();
            values.close();
            return value;
        }
    "#,
    );
    run_c_host(
        &source,
        r#"
        #include <stddef.h>
        #include <stdint.h>
        #include <stdlib.h>
        extern int32_t exercise(int32_t);
        static int requests, releases, invalid;
        static void *live;
        int32_t tracked_alloc(uint8_t **out, size_t align, size_t bytes) {
            ++requests;
            if (live || bytes != 16 || align != sizeof(void *)) invalid = 1;
            if (requests == 3) return 12;
            live = malloc(bytes);
            *out = live;
            return live ? 0 : 12;
        }
        void tracked_release(uint8_t *base) {
            if (!live || base != live) { invalid = 1; return; }
            ++releases;
            free(live);
            live = NULL;
        }
        int main(void) {
            if (exercise(0) != 41 || releases != 1 || live) return 1;
            if (exercise(1) != 42 || releases != 2 || live) return 2;
            if (exercise(2) != 2 || releases != 2 || live) return 3;
            return invalid || requests != 3;
        }
    "#,
    );
}

#[test]
fn plain_buffer_respects_the_initialized_prefix_and_record_stride() {
    run_all_modes(
        r#"
        use core.memory.PlainBuffer;
        use core.option.Option;
        fn main(): i32 {
            var values = PlainBuffer<i32>.new(3);
            assert(values.capacity() == 3);
            assert(values.push(40));
            assert(values.push(42));
            assert(values.len() == 2);
            let result = match values.pop() {
                Option.Some(item) => item,
                Option.None => 0,
            };
            values.close();
            values.close();
            assert(!values.push(1));
            return result;
        }
    "#,
    );
    run_all_modes(
        r#"
        use core.memory.PlainBuffer;
        use core.option.Option;
        #[repr(C)] struct Record { pub a: u8; pub b: i32 }
        fn main():i32 {
            var values = PlainBuffer<Record>.new(1);
            assert(values.push(Record { a: 12, b: 42 }));
            assert(!values.push(Record { a: 11, b: 40 }));
            return match values.pop() {
                Option.Some(item) => item.b,
                Option.None => 0,
            };
        }
    "#,
    );
    run_all_modes(
        r#"
        fn main(): i32 {
            var data: {i32; 2} = {0, 0};
            unsafe* {
                let p = &var data;
                *p = {11, 42};
            }
            return data[1];
        }
    "#,
    );
    run_all_modes(
        r#"
        unsafe fn identity<T: Plain>(p: *T): T {
            unsafe* { return *p; }
        }
        fn main(): i32 {
            let x = 42;
            unsafe* { return identity<i32>(&x); }
        }
    "#,
    );
    run_all_modes(
        r#"
        fn main(): i32 {
            let n = 42;
            unsafe* {
                var p = &n;
                if true { let x = 1; p = &x; }
                p = &n;
                return *p;
            }
        }
    "#,
    );
}

#[test]
fn plain_buffer_cleanup_survives_a_sibling_destructor_fault() {
    // Record each release on the unwind path without changing the allocator.
    let mut source =
        include_str!("../../../stdlib/memory.cl").replace("free(data);", "print(7); free(data);");
    source.push_str(
        r#"
        class Broken {
            new() {}
            drop() { assert(false); }
        }
        fn main() {
            var values = PlainBuffer<i32>.new(4);
            assert(values.push(3));
            let broken = Broken.new();
        }
    "#,
    );
    let project = Project::new(&source);
    for mode in [&["--release"][..], &["--release", "--coli-only"][..]] {
        let mut args = vec!["run", "main.cl"];
        args.extend_from_slice(mode);
        let output = project.run(&args);
        assert_eq!(output.status.code(), Some(101), "{output:?}");
        assert_eq!(output.stdout, b"7", "{output:?}");
        assert!(String::from_utf8_lossy(&output.stderr).contains("Clust panic"));
    }
}

#[test]
fn c_host_checks_posix_alignment_and_zero_initialization() {
    run_c_host(
        r#"
        use core.memory.{allocate,zero_bytes,release};

        pub extern "C" fn storage(count: usize, stride: usize, align: usize): var *u8 {
            let p = allocate(count, stride, align);
            unsafe* {
                if (p as usize) != 0 { zero_bytes(p, count * stride); }
            }
            return p;
        }

        pub extern "C" fn dispose(p: var *u8) {
            unsafe* { release(p); }
        }
    "#,
        r#"
        #include <stdint.h>
        #include <stddef.h>
        extern uint8_t *storage(size_t, size_t, size_t);
        extern void dispose(uint8_t *);
        int main(void) {
            if (storage(1,1,0) || storage(2,1,3) || storage(0,4,8) ||
                storage(1,0,8) || storage(SIZE_MAX,8,64)) return 4;
            dispose(NULL);
            for (size_t a = 1; a <= 4096; a <<= 1) {
                for (size_t n = 1; n <= 1024; ++n) {
                    uint8_t *p = storage(n, 3, a);
                    if (!p || (uintptr_t)p % a) return 1;
                    for (size_t i = 0; i < 3*n; ++i) {
                        if (p[i]) return 2;
                        p[i] = 0xab;
                    }
                    dispose(p);
                }
            }
            return 0;
        }
    "#,
    );
}

#[test]
fn suspension_accounts_for_pending_destructors_and_container_payloads() {
    let owner = r#"
        class ReadOnDrop {
            p: *i32
            new(p: *i32) { self.p = p; }
            drop() { unsafe* { print(*self.p); } }
        }
        class Wrapper {
            r: ReadOnDrop
            new(p: *i32) { self.r = ReadOnDrop.new(p); }
        }
    "#;
    for setup in [
        "let r = ReadOnDrop.new(&n);",
        "let r = Wrapper.new(&n);",
        "var ps: Array<*i32> = []; ps.push(&n);",
    ] {
        let project = Project::new(&format!(
            "{owner} fn main(): async i32 {{ let n = 7; unsafe* {{ {setup} yield_now(); }} return 0; }}"
        ));
        let output = project.run(&["check", "main.cl"]);
        let error = String::from_utf8_lossy(&output.stderr);
        assert!(
            output.status.code() == Some(1) && error.contains("E0950"),
            "{setup}: {error}"
        );
    }

    let project = Project::new(&format!(
        r#"{owner}
        fn main(): async i32 {{
            let n = 7;
            unsafe* {{ let r = ReadOnDrop.new(&n); }}
            yield_now();
            unsafe* {{ let next = ReadOnDrop.new(&n); }}
            return 42;
        }}"#
    ));
    for mode in [&["--release"][..], &["--release", "--coli-only"][..]] {
        let mut args = vec!["run", "main.cl"];
        args.extend_from_slice(mode);
        let output = project.run(&args);
        assert_eq!(output.status.code(), Some(42), "{output:?}");
        assert_eq!(output.stdout, b"77", "{output:?}");
    }
}

// Exercise A8.4, the previous PURO pipeline and the COLI-only control.
const PIPELINES: [(&str, &[&str]); 3] = [("a8.4", &[]), ("off", &[]), ("off", &["--coli-only"])];

fn run_trace(source: &str, status: i32, stdout: &[u8]) {
    let project = Project::new(source);
    for (semantic, flags) in PIPELINES {
        let output = Command::new(env!("CARGO_BIN_EXE_clust"))
            .current_dir(&project.0)
            .env("CLUST_SEMANTIC", semantic)
            .args(["run", "main.cl", "--release"])
            .args(flags)
            .output()
            .unwrap();
        assert_eq!(
            output.status.code(),
            Some(status),
            "{semantic} {flags:?}: {output:?}"
        );
        assert_eq!(output.stdout, stdout, "{semantic} {flags:?}: {output:?}");
        if status == 101 {
            assert!(String::from_utf8_lossy(&output.stderr).contains("Clust panic"));
        }
    }
}

fn rejected(cases: &[(&str, &str)]) {
    for &(source, code) in cases {
        let project = Project::new(source);
        for (semantic, flags) in PIPELINES {
            let output = Command::new(env!("CARGO_BIN_EXE_clust"))
                .current_dir(&project.0)
                .env("CLUST_SEMANTIC", semantic)
                .args(["emit-llvm", "main.cl", "--release"])
                .args(flags)
                .output()
                .unwrap();
            let error = String::from_utf8_lossy(&output.stderr);
            assert!(
                output.status.code() == Some(1) && error.contains(code),
                "{semantic} {flags:?} {source}: {error}"
            );
        }
    }
}

#[test]
fn raw_aliases_do_not_survive_moves_mutable_outputs_or_cleanup() {
    rejected(&[
        ("fn leak(c:bool):*i32 { let n=1; unsafe* { var a=(0 as usize) as *i32; var b=a; let p=if c {&var a} else {&var b}; *p=&n; return a; } } fn main() {}", "E0506"),
        ("fn leak(c:bool):*i32 { let n=1; unsafe* { var a=&n; var b=(0 as usize) as *i32; let p=if c {&a} else {&b}; return *p; } } fn main() {}", "E0506"),
        ("fn leak():Array<*i32> { let n=1; unsafe* { var a:Array<*i32> = []; a.push(&n); return a; } } fn main() {}", "E0506"),
        ("fn stash(var p:*i32, x:*i32) {p=x;} fn leak():*i32 { let n=1; unsafe* {var p=(0 as usize) as *i32; stash(p,&n); return p;} } fn main() {}", "E0506"),
        ("fn stash(p:var * *i32, x:*i32) {unsafe* {*p=x;} } fn leak():*i32 { let n=1; unsafe* {var p=(0 as usize) as *i32; stash(&var p,&n); return p;} } fn main() {}", "E0506"),
        ("class Reader { p:*i32; new(p:*i32) {self.p=p;} drop(){unsafe*{print(*self.p);}} } fn main() {unsafe*{var a=Reader.new((0 as usize) as *i32); if true {let n=1; a=Reader.new(&n);} }}", "E0506"),
        ("class Num {pub x:i32; new(){ self.x=1; } drop(){print(self.x);} } fn main():i32 {var a=Num.new(); unsafe*{let p=&a.x; let arr=[a]; return *p;}}", "E0506"),
        ("class Num {pub x:i32; new(){ self.x=1; } drop(){print(self.x);} } fn main():i32 {var a=Num.new(); unsafe*{let p=&a.x; a=Num.new(); return *p;}}", "E0506"),
        ("fn child(p:usize):i32 { return 0; } fn main():async i32 {let x=1; unsafe* {let p=&x as usize; let t=spawn(child(p)); return 1;} }", "E0950"),
        ("fn leak():*i32 { let n=1; unsafe*{var a=&n; let p=&var a; *p=&n; return a;}} fn main() {}", "E0506"),
        ("#[repr(C)] struct Pair {pub a:*i32; pub b:*i32} fn leak():Pair {let n=1; unsafe* {var r=Pair {a:&n,b:&n}; let p=&var r.a; *p=(0 as usize) as *i32; return r;}} fn main() {}", "E0506"),
    ]);
}

#[test]
fn indirect_rebinding_does_not_prove_a_complete_store() {
    for redirect in [
        "let slot = &var alias; *slot = &var other;",
        "redirect(alias, &var other);",
    ] {
        let source = format!(
            r#"
            fn redirect(var dst: var * *i32, src: var * *i32) {{ dst = src; }}
            fn leak(input: *i32): *i32 {{
                let n = 1;
                unsafe* {{
                    var current = &n;
                    var other = input;
                    var alias = &var current;
                    {redirect}
                    *alias = input;
                    return current;
                }}
            }}
            fn main() {{}}
        "#
        );
        rejected(&[(&source, "E0506")]);
    }
}

#[test]
fn application_imports_cannot_claim_the_bundled_stream_contract_by_name() {
    rejected(&[(
        r#"
        extern "C" fn fopen(path: *u8, mode: *u8): var *u8;
        fn leak(): var *u8 {
            let mode: {u8; 2} = {114, 0};
            unsafe* { return fopen(&mode[0], &mode[0]); }
        }
        fn main() {}
    "#,
        "E0506",
    )]);
}

#[test]
fn owned_slots_require_distinct_buffers_and_live_values() {
    rejected(&[
        ("use core.memory.OwnedSlots; fn main() {var a=OwnedSlots<i32>.new(2); a.initialize(1); a.move_last_from(a);}", "E0381"),
        ("use core.memory.OwnedSlots; class T {new(){} drop(){print(1);} } fn main() {var a=OwnedSlots<T>.new(2); let value=T.new(); a.initialize(value); a.initialize(value);}", "E0384"),
    ]);
}

#[test]
fn exact_indirect_replacement_ends_only_the_old_dependency() {
    run_trace(
        r#"
        fn select(input: *i32): *i32 {
            let n = 1;
            unsafe* {
                var current = &n;
                let p = &var current;
                let alias = p;
                *alias = input;
                return current;
            }
        }
        fn main(): i32 {
            let n = 42;
            unsafe* {
                var entries: Array<*i32> = [];
                entries.push(select(&n));
                return *entries[0];
            }
        }
        "#,
        42,
        b"",
    );
}

const TOKEN: &str = r#"
use core.memory.OwnedSlots;
use core.option.Option;
class Token {
    pub id: i32
    new(id: i32) { self.id = id; }
    drop() { print(self.id); assert(self.id != 9); }
}
"#;

#[test]
fn owned_slots_transfer_drop_and_reject_without_duplicating_owners() {
    run_trace(
        &format!(
            "{TOKEN}{}",
            r#"
        fn main(): i32 {
            var empty = OwnedSlots<Token>.new(0);
            empty.initialize(Token.new(4));
            assert(!empty.drop_last());
            var src = OwnedSlots<Token>.new(3);
            var dst = OwnedSlots<Token>.new(1);
            assert(!dst.move_last_from(src));
            src.initialize(Token.new(1));
            src.initialize(Token.new(2));
            src.initialize(Token.new(3));
            src.initialize(Token.new(5));
            assert(dst.move_last_from(src));
            assert(!dst.move_last_from(src));
            assert(dst.drop_last());
            assert(!dst.drop_last());
            assert(src.len() == 2);
            let out = src.take();
            src.drop_all();
            src.drop_all();
            return match out { Option.Some(t) => t.id + 40, Option.None => 0, };
        }
        "#
        ),
        42,
        b"45312",
    );
}

#[test]
fn owned_slots_remove_before_a_destructor_fails() {
    for (operation, trace) in [
        ("s.drop_last();", "91"),
        ("s.initialize(Token.new(2)); s.drop_all();", "192"),
    ] {
        run_trace(
            &format!("{TOKEN} fn main() {{ var s = OwnedSlots<Token>.new(4); s.initialize(Token.new(1)); s.initialize(Token.new(9)); {operation} }}"),
            101,
            trace.as_bytes(),
        );
    }
}

#[test]
fn c_resume_layout_and_posix_thread_round_trip() {
    let source = concat!(
        include_str!("../../../runtime/clust/request.cl"),
        include_str!("../../../runtime/clust/resume.cl"),
        include_str!("../../../runtime/clust/posix.cl"),
        include_str!("../fixtures/system/callbacks.cl"),
    );
    for (semantic, flags) in PIPELINES {
        run_host_mode(
            source,
            include_str!("../fixtures/system/callbacks.c"),
            Host::Posix,
            semantic,
            flags,
        );
    }
}

#[test]
fn c_callback_signatures_and_scopes_are_checked() {
    rejected(&[
        (
            r#"fn f(cb:extern "C" (i32)=>i32): i32 {return cb(1);} fn main() {}"#,
            "E0500",
        ),
        (
            r#"fn f(x:i32):i32 {return x;} fn main(){let cb:extern "C" (i32)=>i32 = f;}"#,
            "E0507",
        ),
        (
            r#"unsafe fn f(x:i32):i32 {return x;} fn main(){let cb:extern "C" (i32)=>i32 = f;}"#,
            "E0507",
        ),
        (
            r#"extern "C" fn host(x:i32):i32; fn main(){let cb:extern "C" (u32)=>i32 = host;}"#,
            "E0507",
        ),
        (
            r#"fn main(){let cb:extern "C" (i32)=>i32 = (n:i32)=>i32{return n;};}"#,
            "E0507",
        ),
        (
            r#"fn main(){let x=2;let cb:extern "C" (i32)=>i32 = (n:i32)=>i32{return n+x;};}"#,
            "E0405",
        ),
        (
            r#"fn f(cb:extern "C" (i32)=>i32) {let g:unsafe (i32)=>i32 = cb;} fn main() {}"#,
            "E0320",
        ),
        (r#"fn f(cb:extern "C" (u16)=>i32) {} fn main() {}"#, "E0507"),
        (
            r#"fn f(cb:extern "C" (var i32)=>i32) {} fn main() {}"#,
            "E0507",
        ),
        (
            r#"fn f(cb:extern "C" (i32)=>async i32) {} fn main() {}"#,
            "E0200",
        ),
        (
            r#"fn main():async i32{let g:extern "C" (i32)=>i32 = null;yield_now();unsafe*{return g(2);}}"#,
            "E0950",
        ),
    ]);
}

#[test]
fn null_callback_checks_run_cleanup_before_the_fault() {
    run_trace(
        r#"
        class Cleanup { new() {} drop() {print(7);} }
        fn main():i32 {
            let owner = Cleanup.new();
            let cb: extern "C" (i32) => i32 = null;
            unsafe* {return cb(42);}
        }
        "#,
        101,
        b"7",
    );
}

#[test]
fn failing_export_cleans_up_and_stops_at_the_c_boundary() {
    // Observe the actual abort in the child host process. A normal return,
    // a skipped destructor and duplicate cleanup all fail independently.
    run_c_host(
        r#"
        extern "C" fn cleaned();
        class Cleanup {
            new() {}
            drop() { unsafe* { cleaned(); } }
        }
        pub extern "C" fn dispatch(cb: extern "C" () => ()) {
            let owner = Cleanup.new();
            unsafe* { cb(); }
        }
        "#,
        r#"
        #include <signal.h>
        #include <stdlib.h>
        extern void dispatch(void (*cb)(void));
        static volatile sig_atomic_t releases;
        void cleaned(void) { ++releases; }
        static void stopped(int sig) {
            _Exit(sig == SIGABRT && releases == 1 ? 0 : 2);
        }
        int main(void) {
            if (signal(SIGABRT, stopped) == SIG_ERR) return 3;
            dispatch(NULL);
            return 1;
        }
        "#,
    );
}

#[test]
fn owned_slots_reuse_capacity_with_nested_array_owners() {
    run_trace(include_str!("../fixtures/system/owned.cl"), 42, b"");
}

#[test]
fn retained_c_callbacks_follow_the_runtime_root_through_yield_timer_and_fault() {
    let source = concat!(
        include_str!("../../../runtime/clust/request.cl"),
        include_str!("../../../runtime/clust/resume.cl"),
        include_str!("../fixtures/system/scheduler.cl"),
    );
    for (semantic, flags) in PIPELINES {
        run_host_mode(
            source,
            include_str!("../fixtures/system/scheduler.c"),
            Host::Scheduler,
            semantic,
            flags,
        );
    }
}

fn system_ir(source: &str, semantic: &str, flags: &[&str]) -> String {
    let project = Project::new(source);
    let output = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_SEMANTIC", semantic)
        .args(["emit-llvm", "main.cl", "--release"])
        .args(flags)
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout).unwrap()
}

#[test]
fn c_resume_exports_have_the_platform_signature_and_no_unwind() {
    for (semantic, flags) in PIPELINES {
        let ir = system_ir(
            concat!(
                include_str!("../../../runtime/clust/request.cl"),
                include_str!("../../../runtime/clust/resume.cl"),
            ),
            semantic,
            flags,
        );
        let entry = ir
            .lines()
            .find(|line| line.starts_with("define i32 @clust_resume_entry_v1("))
            .unwrap();
        assert_eq!(entry.matches("ptr ").count(), 4, "{entry}");
        assert!(entry.ends_with(" nounwind {"), "{entry}");
        assert!(ir.lines().any(|line| line.contains("call i32 %")
            && line.matches("ptr ").count() == 4
            && line.ends_with(" nounwind")));
    }
}

#[test]
fn atomic_words_return_the_observed_value_in_all_modes() {
    run_all_modes(include_str!("../fixtures/system/atomic_values.cl"));
    run_trace(
        r#"
        fn main(): i32 {
            var word: u32 = 4294967295;
            var signed: i64 = 9223372036854775807;
            var n: usize = 0;
            var m: isize = 0;
            unsafe* {
                atomic_fetch_add(&var word, 1, "relaxed");
                assert(word == 0);
                atomic_fetch_add(&var signed, 1, "acq_rel");
                assert(signed < 0);
                atomic_store(&var n, 42, "seq_cst");
                atomic_store(&var m, -1, "relaxed");
                assert(atomic_exchange(&var m, 1, "relaxed") == -1);
                return atomic_load(&n, "acquire") as i32;
            }
        }
    "#,
        42,
        b"",
    );
}

#[test]
fn atomic_memory_operations_keep_width_order_and_alignment() {
    for (semantic, flags) in PIPELINES {
        let ir = system_ir(
            include_str!("../fixtures/system/atomic_values.cl"),
            semantic,
            flags,
        );
        for (prefix, suffix) in [
            ("store atomic i64 ", " release, align 8"),
            ("load atomic i64,", " acquire, align 8"),
            ("load atomic i32,", " seq_cst, align 4"),
            ("atomicrmw xchg ptr ", " acq_rel, align 8"),
            ("cmpxchg ptr ", " acq_rel acquire, align 8"),
            ("cmpxchg ptr ", " seq_cst seq_cst, align 8"),
            ("atomicrmw add ptr ", " monotonic, align 4"),
            ("atomicrmw add ptr ", " monotonic, align 8"),
            ("atomicrmw sub ptr ", " release, align 8"),
            ("atomicrmw and ptr ", " acquire, align 8"),
            ("atomicrmw or ptr ", " seq_cst, align 8"),
            ("atomicrmw xor ptr ", " acq_rel, align 8"),
        ] {
            assert!(
                ir.lines()
                    .any(|line| line.contains(prefix) && line.ends_with(suffix)),
                "{semantic} {flags:?} {prefix}...{suffix}"
            );
        }
        for order in ["acquire", "release", "acq_rel", "seq_cst"] {
            assert!(ir.contains(&format!("  fence {order}\n")));
        }
    }
}

#[test]
fn atomic_orders_are_checked_for_each_operation_and_cas_pair() {
    let orders = ["relaxed", "acquire", "release", "acq_rel", "seq_cst"];
    // Allowed failure orders indexed by the success order. In particular,
    // a release success cannot acquire a failed read.
    let permitted: [&[usize]; 5] = [&[0], &[0, 1], &[0], &[0, 1], &[0, 1, 4]];
    for (i, success) in orders.iter().enumerate() {
        for (j, failure) in orders.iter().enumerate() {
            let source = format!(
                r#"fn main() {{ var n = 0; unsafe* {{
                atomic_compare_exchange(&var n, 0, 1, "{success}", "{failure}");
            }} }}"#
            );
            let output = Project::new(&source).run(&["emit-llvm", "main.cl"]);
            if permitted[i].contains(&j) {
                assert!(output.status.success(), "{source}: {output:?}");
            } else {
                assert_eq!(output.status.code(), Some(1), "{source}");
                assert!(
                    String::from_utf8_lossy(&output.stderr).contains("E0508"),
                    "{source}: {output:?}"
                );
            }
        }
    }
    rejected(&[
        (
            r#"fn main(){ let n=1; atomic_load(&n, "relaxed"); }"#,
            "E0500",
        ),
        (
            r#"fn main(){ let n=1; unsafe*{ atomic_store(&n, 2, "relaxed"); } }"#,
            "E0503",
        ),
        (
            r#"fn main(){ let n=1; unsafe*{ atomic_fetch_add(&n, 2, "relaxed"); } }"#,
            "E0503",
        ),
        (
            r#"fn main(){ let n:u8=1; unsafe*{ atomic_load(&n, "relaxed"); } }"#,
            "E0509",
        ),
        (
            r#"fn main(){ let n=1; unsafe*{ atomic_load(&n, "release"); } }"#,
            "E0508",
        ),
        (
            r#"fn main(){ let n=1; unsafe*{ atomic_load(&n, "acq_rel"); } }"#,
            "E0508",
        ),
        (
            r#"fn main(){ var n=1; unsafe*{ atomic_store(&var n, 2, "acquire"); } }"#,
            "E0508",
        ),
        (
            r#"fn main(){ var n=1; unsafe*{ atomic_store(&var n, 2, "acq_rel"); } }"#,
            "E0508",
        ),
        (
            r#"fn main(){ unsafe*{ atomic_fence("relaxed"); } }"#,
            "E0508",
        ),
        (
            r#"fn main(){ unsafe*{ atomic_fence("unknown"); } }"#,
            "E0508",
        ),
        (
            r#"fn main(){ let order="seq_cst"; unsafe*{ atomic_fence(order); } }"#,
            "E0508",
        ),
        (r#"fn main(){ unsafe*{ atomic_fence(); } }"#, "E0313"),
        (
            r#"fn main(){ var n=1; let v:u32=1; unsafe*{ atomic_exchange(&var n, v, "acquire"); } }"#,
            "E0320",
        ),
        (
            r#"fn leak(p:var *usize){ let n=1; unsafe*{ atomic_store(p, &n as usize, "release"); } } fn main() {}"#,
            "E0506",
        ),
        (
            r#"fn leak():usize { let n=1; var x:usize=0; unsafe*{ atomic_exchange(&var x, &n as usize, "acquire"); return atomic_load(&x, "relaxed"); } } fn main() {}"#,
            "E0506",
        ),
    ]);
}

#[test]
fn invalid_atomic_addresses_fault_before_access_and_run_cleanup() {
    for ptr in [
        "(0 as usize) as var *u64",
        "((&var data as var *u8) + 1) as var *u64",
    ] {
        let source = format!(
            r#"
            class Cleanup {{ new() {{}} drop() {{ print(7); }} }}
            fn main() {{
                let guard = Cleanup.new();
                var data:u64 = 42;
                unsafe* {{ atomic_fetch_add({ptr}, 1, "acq_rel"); }}
            }}
        "#
        );
        run_trace(&source, 101, b"7");
    }
}

#[test]
fn atomic_word_updates_and_publication_survive_contention() {
    let source = concat!(
        include_str!("../../../runtime/clust/shared_word.cl"),
        include_str!("../fixtures/system/atomic_threads.cl"),
    );
    for (semantic, flags) in PIPELINES {
        run_host_mode(
            source,
            include_str!("../fixtures/system/atomic_threads.c"),
            Host::Threads,
            semantic,
            flags,
        );
    }
}

#[test]
fn posix_failure_statuses_preserve_outputs_and_join_failure_aborts() {
    let source = concat!(
        include_str!("../../../runtime/clust/posix.cl"),
        r#"
        pub extern "C" fn simulate_clock(out: var *u64): i32 {
            unsafe* { return clust_posix_monotonic_ns_v1(out); }
        }
        pub extern "C" fn simulate_start(entry: extern "C" (var *()) => var *(),
                                          owner: extern "C" (var *()) => (), result: var *var *()): i32 {
            unsafe* {
                let p = (0 as usize) as var *();
                return with_worker(entry, p, owner, p, result);
            }
        }
    "#
    );
    for (semantic, flags) in PIPELINES {
        run_host_mode(
            source,
            include_str!("../fixtures/system/posix_faults.c"),
            Host::Threads,
            semantic,
            flags,
        );
    }
}

#[test]
fn retained_callback_binding_cannot_return_a_local_context() {
    rejected(&[(
        concat!(
            include_str!("../../../runtime/clust/request.cl"),
            include_str!("../../../runtime/clust/resume.cl"),
            r#"
        fn leak(): ResumeBinding {
            var local = 42;
            unsafe* {
                return ResumeBinding { context: &var local as var *(), entry: clust_resume_entry_v1 };
            }
        }
        fn main() {}
        "#
        ),
        "E0506",
    )]);
}

#[test]
fn thread_keys_isolate_workers_and_drain_once_on_return_or_error() {
    let source = concat!(
        include_str!("../../../runtime/clust/thread_local.cl"),
        include_str!("../fixtures/system/thread_local.cl"),
    );
    for (semantic, flags) in PIPELINES {
        run_host_mode(
            source,
            include_str!("../fixtures/system/thread_local.c"),
            Host::Posix,
            semantic,
            flags,
        );
    }
}

const MONITOR_SOURCE: &str = concat!(
    include_str!("../../../runtime/clust/posix.cl"),
    include_str!("../../../runtime/clust/thread_local.cl"),
    include_str!("../../../runtime/clust/sync.cl"),
    "\n",
    include_str!("../fixtures/system/sync.cl"),
);

#[test]
fn scoped_monitors_and_wake_queues_survive_cancellation_and_shutdown() {
    for (semantic, flags) in PIPELINES {
        run_host_mode(
            MONITOR_SOURCE,
            include_str!("../fixtures/system/sync.c"),
            Host::Posix,
            semantic,
            flags,
        );
    }
}

#[test]
fn monitor_scopes_release_only_initialized_resources_on_error() {
    for (semantic, flags) in PIPELINES {
        run_host_mode(
            MONITOR_SOURCE,
            include_str!("../fixtures/system/sync_faults.c"),
            Host::Threads,
            semantic,
            flags,
        );
    }
}

#[test]
fn pointer_export_returns_the_original_address() {
    run_c_host(
        r#"
        pub extern "C" fn store(p: var *i32): *i32 {
            unsafe* { *p = 42; return p as *i32; }
        }
        "#,
        r#"
        #include <stdint.h>
        extern const int32_t *store(int32_t *);
        int main(void) {
            int32_t x = 0;
            return store(&x) == &x && x == 42 ? 0 : 1;
        }
        "#,
    );
}

#[test]
fn c_callbacks_round_trip_through_a_record() {
    for (semantic, flags) in PIPELINES {
        run_host_mode(
            include_str!("../fixtures/system/callback_abi.cl"),
            include_str!("../fixtures/system/callback_abi.c"),
            Host::Plain,
            semantic,
            flags,
        );
    }
}

#[test]
fn c_callback_exports_have_the_platform_signature_and_no_unwind() {
    for (semantic, flags) in PIPELINES {
        let ir = system_ir(
            include_str!("../fixtures/system/callback_abi.cl"),
            semantic,
            flags,
        );
        let entry = ir
            .lines()
            .find(|line| line.starts_with("define i32 @invoke("))
            .unwrap();
        assert_eq!(entry.matches("ptr ").count(), 4, "{entry}");
        assert!(entry.ends_with(" nounwind {"), "{entry}");
        assert!(ir.lines().any(|line| line.contains("call i32 %")
            && line.matches("ptr ").count() == 4
            && line.ends_with(" nounwind")));
    }
}

#[test]
fn callback_record_rejects_a_local_context() {
    rejected(&[(
        concat!(
            include_str!("../fixtures/system/callback_abi.cl"),
            r#"
        fn leak(): Binding {
            var local = 42;
            unsafe* {
                return Binding { context: &var local as var *(), apply: add };
            }
        }
        fn main() {}
        "#
        ),
        "E0506",
    )]);
}
