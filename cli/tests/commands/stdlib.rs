use super::*;

#[cfg(any(target_os = "linux", target_os = "macos"))]
pub(super) fn programs(source: &str, check: impl Fn(&Project)) {
    for compiler in [None, Some("--by-rust-compile")] {
        for profile in [None, Some("--release")] {
            let project = Project::new(source);
            let mut args = vec!["build", "main.cl", "-o", "app"];
            args.extend(compiler);
            args.extend(profile);
            let result = project.run(&args);
            assert!(
                result.status.success(),
                "{args:?}: {}",
                String::from_utf8_lossy(&result.stderr)
            );
            check(&project);
        }
    }
}

pub(super) fn exercise(source: &str, expected: &[u8]) {
    let project = Project::new(source);
    for driver in [None, Some("--by-rust-compile")] {
        for profile in [None, Some("--release")] {
            let mut args = vec!["run", "main.cl"];
            args.extend(driver);
            args.extend(profile);
            let output = project.run(&args);
            assert!(
                output.status.success(),
                "{args:?}: {}",
                String::from_utf8_lossy(&output.stderr)
            );
            assert_eq!(output.stdout, expected, "{args:?}");
        }
    }
}

#[test]
fn option_and_result_preserve_short_circuiting_and_cleanup() {
    exercise(
        include_str!("../fixtures/stdlib/results.cl"),
        b"17\n11\n12\n",
    );
}

#[test]
fn vector_operations_move_owners_and_keep_survivor_order() {
    exercise(include_str!("../fixtures/stdlib/vector.cl"), b"2\n3\n1\n");
}

#[test]
fn ordered_collections_and_stable_sort() {
    exercise(include_str!("../fixtures/stdlib/collections.cl"), b"");
}

#[test]
fn decimal_boundaries_and_math() {
    exercise(include_str!("../fixtures/stdlib/numbers.cl"), b"");
}

#[test]
fn utf8_patterns_and_formatting() {
    exercise(include_str!("../fixtures/stdlib/text.cl"), b"");
}

#[test]
fn arithmetic_mode_and_fault_cleanup() {
    let overflow = Project::new(
        "use core.math.{abs, I32_MIN};
         fn main(): i32 { assert(abs(I32_MIN) == I32_MIN); return 0; }",
    );
    let callback = Project::new(
        "use core.option.{Option, map};
         class Item {
             id: i32
             new(id: i32) { self.id = id; }
             drop() { println(self.id); }
         }
         fn fail(item: Item): i32 { assert(false); return 0; }
         fn main(): i32 {
             let owned = Option<Item>.Some(Item.new(8));
             map<Item, i32>(owned, fail);
             return 0;
         }",
    );
    let bounds = Project::new(
        "class Ticket {
             id: i32
             new(id: i32) { self.id = id; }
             drop() { println(self.id); }
         }
         fn main(): i32 {
             var values: Array<Ticket> = [];
             values.push(Ticket.new(1));
             values.swap(0, 1);
             return 0;
         }",
    );
    for driver in [None, Some("--by-rust-compile")] {
        let mut args = vec!["run", "main.cl"];
        args.extend(driver);
        let failed = callback.run(&args);
        assert_eq!(failed.status.code(), Some(101));
        assert_eq!(failed.stdout, b"8\n");
        let output = bounds.run(&args);
        assert_eq!(output.status.code(), Some(101));
        assert_eq!(output.stdout, b"1\n");
        args.push("--overflow-checks=on");
        assert_eq!(overflow.run(&args).status.code(), Some(101));
        args.pop();
        args.push("--overflow-checks=off");
        assert!(overflow.run(&args).status.success());
    }
}

#[test]
fn reference_interpreter_runs_portable_foundations() {
    // The math fixture calls system libm, which requires an executable.
    for source in [
        include_str!("../fixtures/stdlib/collections.cl"),
        include_str!("../fixtures/stdlib/vector.cl"),
        include_str!("../fixtures/stdlib/results.cl"),
        include_str!("../fixtures/stdlib/text.cl"),
    ] {
        let project = Project::new(source);
        let output = project.run(&["eval", "main.cl"]);
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
    }
}
