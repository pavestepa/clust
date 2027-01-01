use super::Project;
use std::fs;

// These runtime cases previously used the generated Rust backend implicitly.
// Keep the execution assertions and check both LLVM boundaries independently.
fn check_llvm_limit(project: &Project, diagnostic: &str) {
    check_backend_limits(project, diagnostic, diagnostic);
}

fn check_backend_limits(project: &Project, native: &str, reference: &str) {
    let clust = project.run(&["emit-llvm", "main.cl"]);
    let rust = project.run(&["--by-rust-compile", "emit-llvm", "main.cl"]);
    for (output, diagnostic) in [(clust, native), (rust, reference)] {
        assert_eq!(output.status.code(), Some(1));
        assert_eq!(String::from_utf8_lossy(&output.stderr).trim(), diagnostic);
    }
}

#[test]
fn owner_local_tasks_defer_calls_and_consume_join_handles() {
    let project = Project::new(
        r#"
        fn delayed(value:i32): async i32 {print(value);sleep_millis(100);print(value+1);return value+1;}
        fn fast(value:i32): async i32 {print(value);return value+1;}
        fn main(): async i32 {
            let first: Task<i32> = spawn(delayed(1));
            let second = spawn(fast(3));
            return second.join()+first.join();
        }
    "#,
    );
    let output = project.run(&["run", "main.cl"]);
    assert_eq!(
        output.status.code(),
        Some(6),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(String::from_utf8_lossy(&output.stdout), "132");
    let twice = Project::new(
        "fn work():i32 {return 1;} fn main():async i32 {let t=spawn(work());let n=t.join();return n+t.join();}",
    );
    let error = twice.run(&["check", "main.cl"]);
    assert!(!error.status.success());
    assert!(String::from_utf8_lossy(&error.stderr).contains("E0384"));
}

#[test]
fn linked_task_through_a_mutable_alias_protects_the_original_until_join() {
    let source = r#"
        class C {
            pub value: i32
            new() { self.value = 1; }
        }
        fn bump(var c: C): i32 { c.value += 1; return c.value; }
        fn main(): async i32 {
            var c = C.new();
            var alias = c;
            let t = spawn(bump(alias));
            // PARENT
            let updated = t.join();
            assert(updated == c.value);
            return updated;
        }
    "#;
    for rust in [false, true] {
        let project = Project::new(source);
        let run = if rust {
            project.run(&["--by-rust-compile", "run", "main.cl"])
        } else {
            project.run(&["run", "main.cl"])
        };
        assert_eq!(
            run.status.code(),
            Some(2),
            "{}",
            String::from_utf8_lossy(&run.stderr)
        );
        for work in ["c.value += 1;", "let u = spawn(bump(c)); u.join();"] {
            fs::write(project.0.join("main.cl"), source.replace("// PARENT", work)).unwrap();
            let check = if rust {
                project.run(&["--by-rust-compile", "check", "main.cl"])
            } else {
                project.run(&["check", "main.cl"])
            };
            let error = String::from_utf8_lossy(&check.stderr);
            assert!(
                !check.status.success() && error.contains("E0950"),
                "{work}: {error}"
            );
        }
    }
}

#[test]
fn task_cancellation_wakes_a_timer_and_runs_the_child_cleanup() {
    let project = Project::new(
        r#"
        class Guard { new() {} drop() {print(9);} }
        fn child(): async i32 {let guard=Guard.new();print(1);sleep_millis(30000);print(2);return 0;}
        fn main(): async i32 {let task=spawn(child());yield_now();task.cancel();print(3);return 7;}
    "#,
    );
    let output = project.run(&["run", "main.cl"]);
    assert_eq!(
        output.status.code(),
        Some(7),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(String::from_utf8_lossy(&output.stdout), "193");
}

#[test]
fn cancelled_tasks_release_transferred_arguments_exactly_once() {
    let project = Project::new(
        r#"
        class Guard {pub id:i32;new(id:i32){self.id=id;} drop(){print(self.id);} }
        fn child(guard:Guard):async i32 {print(8);sleep_millis(30000);return guard.id;}
        fn main():async i32 {
            let first=spawn(child(Guard.new(1)));
            first.cancel();
            let second=spawn(child(Guard.new(2)));
            yield_now();
            second.cancel();
            return 7;
        }
    "#,
    );
    let output = project.run(&["run", "main.cl"]);
    assert_eq!(
        output.status.code(),
        Some(7),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(String::from_utf8_lossy(&output.stdout), "8182");
}

#[test]
fn joining_a_task_waits_for_cancelled_descendant_cleanup() {
    let project = Project::new(
        r#"
        class Guard { new() {} drop() {print(9);} }
        fn leaf(): async i32 {let guard=Guard.new();sleep_millis(30000);return 1;}
        fn branch(): async i32 {let child=spawn(leaf());yield_now();return 7;}
        fn main(): async i32 {let task=spawn(branch());let value=task.join();print(3);return value;}
    "#,
    );
    let output = project.run(&["run", "main.cl"]);
    assert_eq!(
        output.status.code(),
        Some(7),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(String::from_utf8_lossy(&output.stdout), "93");
}

#[test]
fn joined_task_failure_preserves_child_and_parent_cleanup_order() {
    let project = Project::new(
        r#"
        class Guard {pub id:i32;new(id:i32){self.id=id;} drop(){print(self.id);}}
        fn child():async i32 {let guard=Guard.new(9);yield_now();assert(false);return 1;}
        fn main():async i32 {let guard=Guard.new(8);let task=spawn(child());return task.join();}
    "#,
    );
    let result = project.run(&["run", "main.cl"]);
    assert!(!result.status.success());
    assert_eq!(String::from_utf8_lossy(&result.stdout), "98");
}

#[test]
fn tasks_return_plain_aggregate_results_without_shared_ownership() {
    let project = Project::new(
        r#"
        use core.result.Result;
        fn tuple():async (i32,bool) {yield_now();return (7,true);}
        fn bytes():async {u8;2} {yield_now();return {3,4};}
        fn outcome():async Result<i32,i32> {yield_now();return Result.Ok(7);}
        fn main():async i32 {
            let a:Task<(i32,bool)>=spawn(tuple());
            let b:Task<{u8;2}>=spawn(bytes());
            let c:Task<Result<i32,i32>>=spawn(outcome());
            let first=a.join();let second=b.join();
            assert(first.1 && second[0]==3 && second[1]==4);
            assert(match c.join() {Result.Ok(n)=>n==7,Result.Err(_)=>false});
            let discarded=spawn(outcome());yield_now();discarded.cancel();
            let abandoned=spawn(outcome());yield_now();
            return first.0;
        }
    "#,
    );
    let result = project.run(&["run", "main.cl"]);
    assert_eq!(
        result.status.code(),
        Some(7),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    fs::write(
        project.0.join("main.cl"),
        "fn main():async {let value:Task<*i32>=spawn(dummy());} fn dummy(): i32 {return 1;}",
    )
    .unwrap();
    let checked = project.run(&["check", "main.cl"]);
    assert!(!checked.status.success());
    assert!(
        String::from_utf8_lossy(&checked.stderr).contains("without ownership or raw provenance")
    );
    fs::write(project.0.join("main.cl"), "class Guard {new(){} drop(){print(9);}} fn make():Guard {return Guard.new();} fn main():async {let task=spawn(make());}").unwrap();
    let checked = project.run(&["check", "main.cl"]);
    assert!(!checked.status.success());
    assert!(String::from_utf8_lossy(&checked.stderr).contains("plain-data result"));
}

#[test]
fn tasks_move_owned_classes_and_offload_only_proven_scalar_jobs() {
    let project = Project::new(
        r#"
        class Item {pub value:i32;new(value:i32){self.value=value;} drop(){print(self.value);} }
        fn sum(n:i32):i32 {var i=0;var total=0;while i<n {total+=i;i+=1;}return total;}
        fn consume(item:Item):async i32 {yield_now();assert(sum(item.value)==21);return item.value;}
        fn cpu(value:i32):i32 {return value*2;}
        fn main():async i32 {
            let item=Item.new(7);
            let local=spawn(consume(item));
            let a=spawn(cpu(1));let b=spawn(cpu(2));let c=spawn(cpu(3));let d=spawn(cpu(4));
            assert(a.join()+b.join()+c.join()+d.join()==20);
            return local.join();
        }
    "#,
    );
    check_llvm_limit(&project, "unsupported native spawn signature");
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_WORKERS", "2")
        .env("CLUST_TASK_DIAGNOSTICS", "1")
        .args(["--by-rust-compile", "run", "main.cl"])
        .output()
        .unwrap();
    assert_eq!(
        output.status.code(),
        Some(7),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(String::from_utf8_lossy(&output.stdout), "7");
    assert!(String::from_utf8_lossy(&output.stderr).contains("submitted=5"));
    fs::write(project.0.join("main.cl"), "class Item {pub value:i32;new(){self.value=7;}} fn consume(item:Item):i32{return item.value;} fn main():async i32 {let item=Item.new();let t=spawn(consume(item));return item.value+t.join();}").unwrap();
    for compiler in [
        vec!["run", "main.cl"],
        vec!["--by-rust-compile", "run", "main.cl"],
    ] {
        let output = project.run(&compiler);
        assert_eq!(
            output.status.code(),
            Some(14),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
    }
}

#[test]
fn fault_in_worker_phase_runs_owner_cleanup() {
    let project = Project::new(
        "class Guard {new(){} drop(){print(9);}}
         fn fail(n:i32):i32 {var i=0;while i<n {i+=1;}assert(i==0);return i;}
         fn main():async i32 {let guard=Guard.new();yield_now();return fail(3);}",
    );
    let output = project.run(&["run", "main.cl"]);
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(stderr.contains("main.cl:2:"), "{stderr}");
    assert!(!output.status.success());
    assert_eq!(String::from_utf8_lossy(&output.stdout), "9");
}

#[test]
fn rust_source_waits_for_a_linked_child_on_parent_failure() {
    // The scalar job selects the Rust source fallback. The parent then
    // calls an async forwarder while a different object is in use.
    let project = Project::new(
        r#"
        class Item {
            pub value: i32
            new(value: i32) { self.value = value; }
            drop() { println(self.value); }
        }
        fn double(n: i32): i32 { return n * 2; }
        fn observe(item: Item): async Item { yield_now(); return item; }
        fn child(item: Item): async i32 {
            let token = Item.new(3);
            sleep_millis(500);
            return item.value;
        }
        fn main(): async i32 {
            let scalar = spawn(double(2));
            assert(scalar.join() == 4);
            var item = Item.new(4);
            let task = spawn(child(item));
            let other = Item.new(7);
            let seen = observe(other);
            assert(seen.value == 7);
            assert(false);
            return task.join() + item.value;
        }
    "#,
    );
    let emitted = project.run(&["--by-rust-compile", "emit-rust", "main.cl"]);
    assert!(
        emitted.status.success(),
        "{}",
        String::from_utf8_lossy(&emitted.stderr)
    );
    let run = project.run(&["--by-rust-compile", "run", "main.cl"]);
    assert_eq!(
        run.status.code(),
        Some(101),
        "{}",
        String::from_utf8_lossy(&run.stderr)
    );
    assert_eq!(run.stdout, b"3\n7\n4\n");
}

#[test]
fn scalar_yields_preserve_live_values_and_reuse_the_frame() {
    let project = Project::new(
        "fn main():async i32 {var n=0;var sum=0;while n<1000 {let next=n+1;sum+=next;yield_now();n+=1;}assert(sum==500500);return 7;}",
    );
    let result = project.run(&["run", "main.cl"]);
    assert_eq!(result.status.code(), Some(7), "{:?}", result.stderr);
    let emitted = project.run(&["emit-rust", "main.cl"]);
    assert!(emitted.status.success());
    let source = String::from_utf8(emitted.stdout).unwrap();
    assert!(source.contains("let mut temporary"));
    assert!(source.contains("return clust_native::Step::Ready(frame)"));
}

#[test]
fn result_position_async_effect_uses_native_continuations() {
    let project = Project::new(
        "fn value(): async i32 {sleep_millis(1);return 7;} fn main(): async {assert(value()==7);}",
    );
    let run = project.run(&["run", "main.cl"]);
    assert_eq!(run.status.code(), Some(0), "{:?}", run.stderr);
    let emitted = project.run(&["emit-rust", "main.cl"]);
    assert!(emitted.status.success());
    let source = String::from_utf8(emitted.stdout).unwrap();
    assert!(source.contains("SleepUntil") && !source.contains("tokio::"));
}

#[test]
fn async_programs_select_the_platform_driver_and_can_call_synchronous_ffi() {
    let project = Project::new("extern \"C\" fn abs(n:i32): i32; fn main(): async i32 {yield_now();unsafe* {return abs(-7);}}");
    let run = std::process::Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_IO_DIAGNOSTICS", "1")
        .args(["run", "main.cl"])
        .output()
        .unwrap();
    assert_eq!(run.status.code(), Some(7), "{:?}", run.stderr);
    let diagnostic = String::from_utf8_lossy(&run.stderr);
    #[cfg(target_os = "linux")]
    assert!(
        diagnostic.contains("backend: Uring") || diagnostic.contains("backend: Epoll"),
        "{diagnostic}"
    );
    #[cfg(target_os = "macos")]
    assert!(
        diagnostic.contains("backend: Kqueue") || diagnostic.contains("backend: Poll"),
        "{diagnostic}"
    );
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
#[test]
fn standard_file_reads_use_owned_driver_requests() {
    let project = Project::new(include_str!("../../../examples/file_read/main.cl"));
    fs::write(project.0.join("sample.txt"), b"Clust\n").unwrap();
    check_backend_limits(
        &project,
        "child suspension requires a nested continuation frame",
        "unsupported native aggregate element",
    );
    let run = project.run(&["--by-rust-compile", "run", "main.cl"]);
    assert!(
        run.status.success(),
        "{}",
        String::from_utf8_lossy(&run.stderr)
    );
    fs::write(project.0.join("main.cl"), r#"
        use core.fs.open;
        use core.result.Result;
        fn main(): async i32 {
            return match open("sample.txt") {
                Result.Ok(file) => {
                    let result = file.read_at(4);
                    assert(match result { Result.Ok(chunk) => chunk.0 == 2 && chunk.1[0] == 116, Result.Err(_) => false });
                    return match file.read_at(6) { Result.Ok(chunk) => if chunk.0 == 0 { 0 } else { 1 }, Result.Err(_) => 2 };
                },
                Result.Err(_) => 3,
            };
        }
    "#).unwrap();
    check_backend_limits(
        &project,
        "child suspension requires a nested continuation frame",
        "unsupported native aggregate element",
    );
    let run = project.run(&["--by-rust-compile", "run", "main.cl"]);
    assert!(
        run.status.success(),
        "{}",
        String::from_utf8_lossy(&run.stderr)
    );
}

#[test]
fn file_request_intrinsics_are_private_to_the_bundled_library() {
    for symbol in [
        "file_read_block",
        "file_write_block",
        "tcp_listen",
        "tcp_connect",
        "tcp_accept",
        "socket_read_block",
        "socket_write_block",
    ] {
        let project = Project::new(&format!(
            "fn main(): async {{ unsafe* {{ {symbol}(1, 0); }} }}"
        ));
        let checked = project.run(&["check", "main.cl"]);
        assert!(!checked.status.success());
        let diagnostic = String::from_utf8_lossy(&checked.stderr);
        assert!(
            diagnostic.contains("unknown function") && diagnostic.contains(symbol),
            "{diagnostic}"
        );
    }
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
#[test]
fn native_tcp_echo_and_cancelled_accept() {
    use std::{
        io::{BufRead, BufReader, Read, Write},
        net::{Ipv4Addr, SocketAddrV4, TcpStream},
        process::{Command, Stdio},
        time::Duration,
    };
    let project = Project::new(
        r#"
        use core.net.{listen, TcpSocket};
        use core.result.Result;
        fn echo(listener:TcpSocket):async i32 {
            let stream=match listener.accept() {Result.Ok(value)=>value,Result.Err(_)=>{return 2;}};
            let block=match stream.receive(1) {Result.Ok(value)=>value,Result.Err(_)=>{return 3;}};
            if block.0!=1 {return 4;}
            return match stream.send_all(block.1,block.0) {Result.Ok(_)=>0,Result.Err(_)=>5};
        }
        fn main():async i32 {
            let listener=match listen({127,0,0,1},0) {Result.Ok(value)=>value,Result.Err(_)=>{return 1;}};
            println(listener.local_port());
            let task=spawn(echo(listener));
            return task.join();
        }
    "#,
    );
    check_llvm_limit(
        &project,
        "child suspension requires a nested continuation frame",
    );
    let built = project.run(&["--by-rust-compile", "build", "main.cl", "-o", "server"]);
    assert!(
        built.status.success(),
        "{}",
        String::from_utf8_lossy(&built.stderr)
    );
    let mut child = Command::new(project.0.join("server"))
        .current_dir(&project.0)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let stdout = child.stdout.take().unwrap();
    let (sender, receiver) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let mut line = String::new();
        let result = BufReader::new(stdout).read_line(&mut line).map(|_| line);
        let _ = sender.send(result);
    });
    let port = receiver
        .recv_timeout(Duration::from_secs(10))
        .map_err(|error| error.to_string())
        .and_then(|line| line.map_err(|error| error.to_string()))
        .and_then(|line| {
            line.trim()
                .parse::<u16>()
                .map_err(|error| format!("{line:?} ({error})"))
        })
        .unwrap_or_else(|error| {
            let _ = child.kill();
            let _ = child.wait();
            let mut stderr = String::new();
            let _ = child.stderr.take().unwrap().read_to_string(&mut stderr);
            panic!(
                "TCP server did not announce a port ({error}), stderr {}",
                stderr
            );
        });
    let exchange = (|| -> std::io::Result<()> {
        let address = SocketAddrV4::new(Ipv4Addr::LOCALHOST, port);
        let mut client = TcpStream::connect_timeout(&address.into(), Duration::from_secs(5))?;
        client.set_read_timeout(Some(Duration::from_secs(5)))?;
        client.write_all(b"x")?;
        let mut reply = [0];
        client.read_exact(&mut reply)?;
        if &reply != b"x" {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidData,
                "incorrect echo",
            ));
        }
        Ok(())
    })();
    let deadline = std::time::Instant::now() + Duration::from_secs(5);
    while exchange.is_ok()
        && child.try_wait().unwrap().is_none()
        && std::time::Instant::now() < deadline
    {
        std::thread::sleep(Duration::from_millis(10));
    }
    if child.try_wait().unwrap().is_none() {
        let _ = child.kill();
    }
    let result = child.wait_with_output().unwrap();
    exchange.unwrap_or_else(|error| {
        panic!(
            "TCP exchange failed ({error}), stderr {}",
            String::from_utf8_lossy(&result.stderr)
        )
    });
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );

    fs::write(project.0.join("main.cl"),r#"
        use core.net.{listen,TcpSocket}; use core.result.Result;
        class Guard {new(){} drop(){print(9);}}
        fn waiting(listener:TcpSocket):async i32 {let guard=Guard.new();let accepted=listener.accept();return 1;}
        fn main():async i32 {
            let listener=match listen({127,0,0,1},0) {Result.Ok(value)=>value,Result.Err(_)=>{return 2;}};
            let task=spawn(waiting(listener));sleep_millis(10);task.cancel();print(3);return 7;
        }
    "#).unwrap();
    check_llvm_limit(
        &project,
        "child suspension requires a nested continuation frame",
    );
    let result = project.run(&["--by-rust-compile", "run", "main.cl"]);
    assert_eq!(
        result.status.code(),
        Some(7),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    assert_eq!(String::from_utf8_lossy(&result.stdout), "93");

    fs::write(
        project.0.join("main.cl"),
        include_str!("../../../examples/tcp_echo/main.cl"),
    )
    .unwrap();
    check_llvm_limit(
        &project,
        "child suspension requires a nested continuation frame",
    );
    let result = project.run(&["--by-rust-compile", "run", "main.cl"]);
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
#[test]
fn cancelled_tcp_receive_closes_the_owned_stream_before_join_returns() {
    let project = Project::new(
        r#"
        use core.net.{listen,connect,TcpSocket}; use core.result.Result;
        class Guard {new(){} drop(){print(9);}}
        fn waiting(stream:TcpSocket):async i32 {let guard=Guard.new();let data=stream.receive(1);return 1;}
        fn branch(stream:TcpSocket):async i32 {let reader=spawn(waiting(stream));sleep_millis(10);return 5;}
        fn main():async i32 {
            let listener=match listen({127,0,0,1},0) {Result.Ok(value)=>value,Result.Err(_)=>{return 2;}};
            let client=match connect({127,0,0,1},listener.local_port()) {Result.Ok(value)=>value,Result.Err(_)=>{return 3;}};
            let stream=match listener.accept() {Result.Ok(value)=>value,Result.Err(_)=>{return 4;}};
            let task=spawn(branch(stream));assert(task.join()==5);
            assert(match client.receive(1) {Result.Ok(block)=>block.0==0,Result.Err(_)=>false});
            assert(match client.receive_exact(1) {Result.Err(_)=>true,Result.Ok(_)=>false});
            print(3);return 7;
        }
    "#,
    );
    check_llvm_limit(
        &project,
        "child suspension requires a nested continuation frame",
    );
    let result = project.run(&["--by-rust-compile", "run", "main.cl"]);
    assert_eq!(
        result.status.code(),
        Some(7),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    assert_eq!(String::from_utf8_lossy(&result.stdout), "93");
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
#[test]
fn standard_file_writes_preserve_offsets_counts_and_owned_buffers() {
    let project = Project::new(
        r#"
        use core.fs.{open, create, open_update};
        use core.result.Result;
        fn main(): async i32 {
            let source = match open("source.txt") {Result.Ok(file) => file, Result.Err(_) => {return 1;}};
            let output = match create("output.txt") {Result.Ok(file) => file, Result.Err(_) => {return 2;}};
            let data = match source.read_at(0) {Result.Ok(chunk) => chunk.1, Result.Err(_) => {return 3;}};
            assert(match output.write_at(2, data, 3) {Result.Ok(n) => n==3, Result.Err(_) => false});
            assert(match output.write_at(0, data, 2) {Result.Ok(n) => n==2, Result.Err(_) => false});
            assert(match output.write_at(0, data, 0) {Result.Ok(n) => n==0, Result.Err(_) => false});
            assert(match output.write_at(0, data, 4097) {Result.Err(_) => true, Result.Ok(_) => false});
            assert(match source.write_at(0, data, 1) {Result.Err(_) => true, Result.Ok(_) => false});
            assert(match source.write_all_at(0, data, 0) {Result.Err(_) => true, Result.Ok(_) => false});
            let update = match open_update("output.txt") {Result.Ok(file) => file, Result.Err(_) => {return 4;}};
            assert(match update.write_at(4, data, 1) {Result.Ok(n) => n==1, Result.Err(_) => false});
            assert(match update.write_range_at(1, data, 2, 2) {Result.Ok(n) => n==2, Result.Err(_) => false});
            assert(match update.write_range_at(0, data, 4095, 2) {Result.Err(_) => true, Result.Ok(_) => false});
            assert(match update.write_all_at(5, data, 5) {Result.Ok(_) => true, Result.Err(_) => false});
            assert(match update.write_all_at(0, data, 0) {Result.Ok(_) => true, Result.Err(_) => false});
            let maximum:u64=18446744073709551615;
            assert(match update.write_all_at(maximum, data, 2) {Result.Err(_) => true, Result.Ok(_) => false});
            return 0;
        }
    "#,
    );
    fs::write(project.0.join("source.txt"), b"Clust\n").unwrap();
    check_backend_limits(
        &project,
        "child suspension requires a nested continuation frame",
        "unsupported native aggregate element",
    );
    let run = project.run(&["--by-rust-compile", "run", "main.cl"]);
    assert!(
        run.status.success(),
        "{}",
        String::from_utf8_lossy(&run.stderr)
    );
    assert_eq!(
        fs::read(project.0.join("output.txt")).unwrap(),
        b"CuslCClust"
    );
    assert_eq!(fs::read(project.0.join("source.txt")).unwrap(), b"Clust\n");
}

#[test]
fn ordinary_calls_suspend_and_resume_through_recursive_frames() {
    let project = Project::new(
        r#"
fn direct(n:i32): i32 {return n*2;}
fn count(n:i32): async i32 {
    if n==0 {sleep_millis(1); return 0;}
    yield_now();
    return count(n-1)+1;
}
fn main(): async i32 {
    var i=0;
    while i<3 {i+=1;yield_now();}
    return direct(count(18))+i+3;
}
"#,
    );
    let emitted = project.run(&["emit-rust", "main.cl"]);
    assert!(
        emitted.status.success(),
        "{}",
        String::from_utf8_lossy(&emitted.stderr)
    );
    let source = String::from_utf8(emitted.stdout).unwrap();
    assert!(source.contains("struct Frame"));
    assert!(source.contains("SleepUntil"));
    assert!(!source.contains("tokio::"));
    assert!(!source.contains("async fn"));
    for args in [vec!["run", "main.cl"], vec!["run", "main.cl", "--release"]] {
        let run = project.run(&args);
        assert_eq!(
            run.status.code(),
            Some(42),
            "{}",
            String::from_utf8_lossy(&run.stderr)
        );
    }
}

#[test]
fn suspension_failure_uses_original_panic_edge() {
    let project = Project::new(
        "fn fail(): async i32 {yield_now();assert(false);return 0;} fn main(): async i32 {return fail();}",
    );
    let run = project.run(&["run", "main.cl"]);
    assert_eq!(
        run.status.code(),
        Some(101),
        "{}",
        String::from_utf8_lossy(&run.stderr)
    );
    assert!(String::from_utf8_lossy(&run.stderr).contains("Clust panic"));
}

#[test]
fn synchronous_programs_keep_the_direct_backend() {
    let project = Project::new("fn main(): i32 {return 42;}");
    let emitted = project.run(&["emit-rust", "main.cl"]);
    assert!(emitted.status.success());
    assert!(!String::from_utf8_lossy(&emitted.stdout).contains("clust_native"));
}

#[test]
fn specialized_generic_calls_propagate_suspension() {
    let project = Project::new("fn pause<T>(value:T): async T {yield_now();return value;} fn main(): async i32 {assert(pause(true));return pause(42);}");
    let run = project.run(&["run", "main.cl", "--release"]);
    assert_eq!(
        run.status.code(),
        Some(42),
        "{}",
        String::from_utf8_lossy(&run.stderr)
    );
}

#[test]
fn sequential_wait_operands_are_evaluated_once_and_in_order() {
    let project = Project::new("fn wait(n:i32): async i32 {print(n);yield_now();print(n+1);return n;} fn main(): async i32 {return wait(1)+wait(3);}");
    let run = project.run(&["run", "main.cl"]);
    assert_eq!(
        run.status.code(),
        Some(4),
        "{}",
        String::from_utf8_lossy(&run.stderr)
    );
    assert_eq!(String::from_utf8_lossy(&run.stdout), "1234");
}

#[test]
fn class_aliases_keep_the_owner_stable_across_suspension() {
    let project =
        Project::new("class C {pub v:i32;new(v:i32){self.v=v;}} fn main(): async i32 {var c=C.new(0);var alias=c;yield_now();alias.v=9;return c.v;}");
    let run = project.run(&["run", "main.cl"]);
    assert_eq!(run.status.code(), Some(9), "{:?}", run.stderr);
}

#[test]
fn async_callable_types_dispatch_to_suspending_or_synchronous_targets() {
    let project = Project::new("fn delayed(n:i32): async i32 {yield_now();return n+1;} fn fast(n:i32): i32 {return n+2;} fn main(): async i32 {var f: var (i32) => async i32=delayed;let first=f(2);f=fast;return first+f(2);}");
    let run = project.run(&["run", "main.cl"]);
    assert_eq!(run.status.code(), Some(7), "{:?}", run.stderr);
    fs::write(project.0.join("main.cl"), "fn main(): async {let value=5;var value;var next: var (i32) => async i32=var (step:i32) => async i32 {yield_now();value+=step;return value;};assert(next(2)==7);assert(value==7);}").unwrap();
    let run = project.run(&["run", "main.cl"]);
    assert!(run.status.success(), "{:?}", run.stderr);
    fs::write(project.0.join("main.cl"), "fn delayed(n:i32): async i32 {yield_now();return n+1;} fn apply(f:(i32)=>async i32,n:i32):async i32 {return f(n);} fn main():async i32 {return apply(delayed,6);}").unwrap();
    let run = project.run(&["run", "main.cl"]);
    assert_eq!(run.status.code(), Some(7), "{:?}", run.stderr);
}

#[test]
fn owned_class_frames_and_borrowed_receivers_survive_waits() {
    let project = Project::new(
        r#"
use core.vec.Vec;
class Item {
    pub value:i32;
    new(n:i32) {self.value=n;}
    pub increment(var self): async i32 {yield_now();self.value+=1;return self.value;}
    drop() {print(self.value);}
}
fn make_item(): async Item {let item=Item.new(40);sleep_millis(1);return item;}
fn consume_item(item:Item): async i32 {var values=Vec<Item>.new();values.push(item);yield_now();return values.at(0).value;}
fn main(): async i32 {
    var item=make_item();
    item.increment();
    item.increment();
    return consume_item(item);
}
"#,
    );
    for args in [vec!["run", "main.cl"], vec!["run", "main.cl", "--release"]] {
        let run = project.run(&args);
        assert_eq!(
            run.status.code(),
            Some(42),
            "{}",
            String::from_utf8_lossy(&run.stderr)
        );
        assert_eq!(String::from_utf8_lossy(&run.stdout), "42");
    }
}

#[test]
fn resource_cleanup_runs_in_original_order_after_suspending_failure() {
    let project = Project::new(
        r#"
class Item {value:i32;new(n:i32){self.value=n;}drop(){print(self.value);}}
fn fail(): async {let child=Item.new(2);yield_now();assert(false);}
fn main(): async {let parent=Item.new(1);fail();}
"#,
    );
    let run = project.run(&["run", "main.cl"]);
    assert_eq!(
        run.status.code(),
        Some(101),
        "{}",
        String::from_utf8_lossy(&run.stderr)
    );
    assert_eq!(String::from_utf8_lossy(&run.stdout), "21");
}

#[test]
fn owned_library_storage_survives_suspension_and_replacement() {
    let project = Project::new(
        r#"
use core.vec.Vec;
class Item {pub value:i32;new(n:i32){self.value=n;}drop(){print(self.value);}}
fn build(): async Vec<Item> {var values=Vec<Item>.new();values.push(Item.new(1));yield_now();values.push(Item.new(2));return values;}
fn main(): async i32 {var values=build();sleep_millis(1);values.set(0,Item.new(3));return values.at(0).value+values.at(1).value;}
"#,
    );
    let run = project.run(&["run", "main.cl"]);
    assert_eq!(
        run.status.code(),
        Some(5),
        "{}",
        String::from_utf8_lossy(&run.stderr)
    );
    assert_eq!(String::from_utf8_lossy(&run.stdout), "132");
}

#[test]
fn destructor_cannot_suspend() {
    let project = Project::new(
        "class Item {new() {} drop() {yield_now();}} fn main() {let item=Item.new();}",
    );
    let check = project.run(&["check", "main.cl"]);
    assert!(!check.status.success());
    assert!(
        String::from_utf8_lossy(&check.stderr).contains("E0950"),
        "{}",
        String::from_utf8_lossy(&check.stderr)
    );
}

#[test]
fn constructors_reject_suspension() {
    let project =
        Project::new("class C { new() { yield_now(); } } fn main(): async { let c = C.new(); }");
    let result = project.run(&["check", "main.cl"]);
    assert!(!result.status.success());
    assert!(String::from_utf8_lossy(&result.stderr).contains("E0950"));
}

#[test]
fn partial_class_construction_drains_only_initialized_fields_after_wait() {
    let project = Project::new(
        r#"
class Item {value:i32;new(n:i32){self.value=n;}drop(){print(self.value);}}
class Pair {
    first:Item; second:Item;
    new(){self.first=Item.new(1);assert(false);self.second=Item.new(2);}
    drop(){print(9);}
}
fn main(): async {yield_now();let pair=Pair.new();}
"#,
    );
    let run = project.run(&["run", "main.cl"]);
    assert_eq!(
        run.status.code(),
        Some(101),
        "{}",
        String::from_utf8_lossy(&run.stderr)
    );
    assert_eq!(String::from_utf8_lossy(&run.stdout), "1");
}

#[test]
fn llvm_continuations_return_resources_without_application_rust() {
    let project = Project::new(
        "class Item {pub n:u8;new(n:u8) {self.n=n;}drop() {write_byte(self.n);}}
         fn make(n:u8):async Item {let item=Item.new(n);yield_now();return item;}
         fn main():async i32 {var a=make(65);a=make(66);return 7;}",
    );
    let result = std::process::Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_CARGO", project.0.join("missing-cargo"))
        .env("CLUST_RUSTC", project.0.join("missing-rustc"))
        .args(["run", "main.cl"])
        .output()
        .unwrap();
    assert_eq!(
        result.status.code(),
        Some(7),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    assert_eq!(result.stdout, b"AB");
}

#[test]
fn native_workers_commit_multiple_arguments_without_rust_fallback() {
    let project = Project::new(
        "fn sum(n:i32, offset:i32):i32 {var i=0;var s=offset;while i<n {s+=i;i+=1;}return s;}
         fn main():async i32 {yield_now();let a=sum(5,2);return sum(3,a);}",
    );
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_RUSTC", project.0.join("missing-rustc"))
        .env("CLUST_CARGO", project.0.join("missing-cargo"))
        .env("CLUST_WORKERS", "2")
        .env("CLUST_TASK_DIAGNOSTICS", "1")
        .args(["run", "main.cl"])
        .output()
        .unwrap();
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert_eq!(output.status.code(), Some(15), "{stderr}");
    assert!(stderr.contains("submitted=2"), "{stderr}");
}

#[test]
fn local_parameter_copies_keep_worker_phases() {
    let project = Project::new(
        "use core.time.{yield_now};
         fn spin(input: u64): u64 { var n = input; var s: u64 = 0; while n > 0 { s += n; n -= 1; } return s; }
         fn job(): async u64 { yield_now(); let r = spin(1000); return r; }
         fn main(): async i32 { let a = spawn(job()); return (a.join() % 251) as i32; }",
    );
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_WORKERS", "2")
        .env("CLUST_TASK_DIAGNOSTICS", "1")
        .args(["run", "main.cl"])
        .output()
        .unwrap();
    // 500500 % 251
    assert_eq!(
        output.status.code(),
        Some(500_500 % 251),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(
        String::from_utf8_lossy(&output.stderr).contains("submitted=1"),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
}

#[test]
fn var_parameters_keep_worker_phases() {
    let project = Project::new(
        "use core.time.{yield_now};
         fn spin(var n: u64): u64 { var s: u64 = 0; while n > 0 { s += n; n -= 1; } return s; }
         fn job(): async u64 { yield_now(); var t: u64 = 1000; let r = spin(t); return r + t; }
         fn main(): async i32 { let a = spawn(job()); return (a.join() % 251) as i32; }",
    );
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_WORKERS", "2")
        .env("CLUST_TASK_DIAGNOSTICS", "1")
        .args(["run", "main.cl"])
        .output()
        .unwrap();
    // spin returns 500500 and leaves t at 0.
    assert_eq!(
        output.status.code(),
        Some(500_500 % 251),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(
        String::from_utf8_lossy(&output.stderr).contains("submitted=1"),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
}

#[test]
fn shared_tasks_commit_consistent_snapshots() {
    let project = Project::new(
        r#"fn update(n: shared i32, stats: shared {requests:u64, errors:u64}): async i32 {
            var i = 0;
            while i < 50 {
                n.edit(v => { v += 1; });
                stats.edit(s => { s.requests += 2; s.errors += 1; });
                assert(stats.read(s => s.requests == s.errors * 2));
                yield_now();
                i += 1;
            }
            return 0;
        }
        fn main(): async i32 {
            let count: shared i32 = shared 0;
            let stats = shared { requests: 0u64, errors: 0u64 };
            let alias = stats;
            let a = spawn(update(count, stats));
            let b = spawn(update(count, alias));
            a.join();
            b.join();
            assert(stats.read(s => s.requests) == 200u64);
            return count.read(n => n);
        }"#,
    );
    let result = project.run(&["run", "main.cl"]);
    assert_eq!(
        result.status.code(),
        Some(100),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
}

#[test]
fn nested_shared_edits_and_pure_calls_use_native_frames() {
    let project = Project::new(
        r#"fn twice(n:u64):u64 { return n*2; }
           fn update(stats:shared {a:{n:u64},b:{n:u64}}):async i32 {
               stats.edit(s=>{s.a.n+=1; s.b.n=twice(s.a.n);});
               return 0;
           }
           fn main():async i32 {
               let stats=shared {a:{n:0u64}, b:{n:0u64}};
               let x=spawn(update(stats));
               let y=spawn(update(stats));
               x.join();
               y.join();
               return stats.read(s=>s.a.n+s.b.n) as i32;
           }"#,
    );
    let result = std::process::Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_RUSTC", project.0.join("missing-rustc"))
        .env("CLUST_CARGO", project.0.join("missing-cargo"))
        .args(["run", "main.cl"])
        .output()
        .unwrap();
    assert_eq!(
        result.status.code(),
        Some(6),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
}
