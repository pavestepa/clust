use super::{stdlib::exercise, Project};

#[test]
fn bounded_channels_transfer_resources_once_and_cancel_waiters() {
    exercise(
        include_str!("../fixtures/stdlib/channels.cl"),
        b"2\n3\n1\n4\n5\n7\n6\n8\n9\n",
    );
}

#[test]
fn lock_aliases_share_storage_and_atomics_return_previous_values() {
    exercise(include_str!("../fixtures/stdlib/locks.cl"), b"2\n42\n");
}

#[test]
fn timed_waits_and_selection_drain_linked_children() {
    exercise(
        include_str!("../fixtures/stdlib/tasks.cl"),
        b"1\n10\n2\n20\n3\n30\n4\n40\n",
    );
}

#[test]
fn group_limits_concurrency_and_stops_after_failure_or_cancellation() {
    exercise(include_str!("../fixtures/stdlib/groups.cl"), b"16\n");
}

#[test]
fn group_drains_a_blocked_producer_and_a_grandchild_before_return() {
    exercise(
        include_str!("../fixtures/stdlib/group_cleanup.cl"),
        b"2\n3\n1\n4\n5\n",
    );
}

#[test]
fn read_fault_releases_the_lease_and_unread_messages() {
    let source = r#"
        use core.sync.{RwLock, Channel};
        class Owned {
            id: i32
            new(id: i32) { self.id = id; }
            drop() { println(self.id); }
        }
        fn fail(item: Owned) { assert(false); }
        fn main(): async i32 {
            let queue = Channel<Owned>.new(2);
            queue.send(Owned.new(1));
            queue.send(Owned.new(2));
            let lock = RwLock<Owned>.new(Owned.new(3));
            lock.read(fail);
            return 0;
        }
    "#;
    for driver in [None, Some("--by-rust-compile")] {
        let project = Project::new(source);
        let mut args = vec!["run", "main.cl"];
        args.extend(driver);
        let output = project.run(&args);
        assert_eq!(output.status.code(), Some(101));
        assert_eq!(output.stdout, b"3\n1\n2\n");
        assert!(String::from_utf8_lossy(&output.stderr).contains("Clust panic"));
    }
}

#[test]
fn readiness_is_a_borrow_and_only_trusted_waits_discharge_linked_loans() {
    for (code, source) in [
        (
            "E0504",
            "fn main():i32 {var v:Array<i32> = []; return core.sync.exchange(v,0,0);}",
        ),
        (
            "E0384",
            r#"
            class Message { new() {} pub read(self): i32 { return 1; } }
            fn main(): i32 {
                let queue = core.sync.Channel<Message>.new(1);
                let m = Message.new();
                queue.try_send(m);
                return m.read();
            }
        "#,
        ),
        (
            "E0384",
            r#"
            fn job(): async i32 { return 0; }
            fn main(): async i32 {
                let t = spawn(job());
                t.join();
                if t.is_finished() { return 1; }
                return 0;
            }
        "#,
        ),
        (
            "E0950",
            r#"
            class Data { pub n: i32; new() { self.n = 0; } }
            fn work(var d: Data): async { yield_now(); d.n = 1; }
            fn main(): async {
                var d = Data.new();
                let t = spawn(work(d));
                if t.is_finished() { d.n = 2; }
                t.join();
            }
        "#,
        ),
        (
            "E0950",
            r#"
            class Data { pub n: i32; new() { self.n = 0; } }
            fn work(var d: Data): async { yield_now(); d.n = 1; }
            fn timeout(t: Task<()>): async { t.join(); }
            fn main(): async {
                var d = Data.new();
                let t = spawn(work(d));
                timeout(t);
                d.n = 2;
            }
        "#,
        ),
    ] {
        for driver in [None, Some("--by-rust-compile")] {
            let project = Project::new(source);
            let mut args = vec!["check", "main.cl"];
            args.extend(driver);
            let output = project.run(&args);
            let error = String::from_utf8_lossy(&output.stderr);
            assert!(
                !output.status.success() && error.contains(code),
                "{args:?} expected {code}, got {error}"
            );
        }
    }
}
