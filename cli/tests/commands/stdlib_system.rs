use super::*;
use std::io::Write;
use std::os::unix::ffi::OsStrExt;
use std::process::Stdio;

fn expect(output: Output, status: i32, stdout: &[u8], stderr: &[u8]) {
    assert_eq!(
        output.status.code(),
        Some(status),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(output.stdout, stdout);
    assert_eq!(output.stderr, stderr);
}

fn programs(source: &str, check: impl Fn(&Project)) {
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

fn app(project: &Project) -> Command {
    let mut command = Command::new(project.0.join("app"));
    command.current_dir(&project.0);
    command
}

fn input(project: &Project, args: &[&str], data: &[u8]) -> Output {
    let mut child = app(project)
        .args(args)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let mut stdin = child.stdin.take().unwrap();
    let bytes = data.to_owned();
    let writer = std::thread::spawn(move || stdin.write_all(&bytes));
    let output = child.wait_with_output().unwrap();
    writer.join().unwrap().unwrap();
    output
}

#[test]
fn files_paths_streams_and_utf8() {
    programs(include_str!("../fixtures/stdlib/system.cl"), |p| {
        expect(app(p).output().unwrap(), 0, b"ok\n", b"");
        assert!(!p.0.join("data").exists());
    });
}

#[test]
fn descriptor_exhaustion_and_failing_consumer_release_owners() {
    programs(include_str!("../fixtures/stdlib/limits.cl"), |p| {
        let output = Command::new("/bin/sh")
            .current_dir(&p.0)
            .args(["-c", "ulimit -n 64 && exec ./app >&-"])
            .output()
            .unwrap();
        expect(output, 0, b"", b"");
    });
}

#[test]
fn retry_after_partial_nonblocking_write_preserves_the_suffix() {
    use std::io::Read;
    use std::os::fd::OwnedFd;
    use std::os::unix::net::UnixStream;
    programs(include_str!("../fixtures/stdlib/short_write.cl"), |p| {
        let (mut reader, writer) = UnixStream::pair().unwrap();
        writer.set_nonblocking(true).unwrap();
        let fd = OwnedFd::from(writer.try_clone().unwrap());
        let mut child = app(p)
            .stdin(Stdio::piped())
            .stdout(Stdio::from(fd))
            .stderr(Stdio::piped())
            .spawn()
            .unwrap();
        let mut ready = [0; 6];
        child
            .stderr
            .as_mut()
            .unwrap()
            .read_exact(&mut ready)
            .unwrap();
        assert_eq!(&ready, b"ready\n");
        // Both descriptors refer to the same open file description.
        writer.set_nonblocking(false).unwrap();
        drop(writer);
        child.stdin.take().unwrap().write_all(b"y").unwrap();
        let mut bytes = Vec::new();
        reader.read_to_end(&mut bytes).unwrap();
        assert!(child.wait().unwrap().success());
        assert_eq!(bytes.len(), 4 * 1024 * 1024);
        assert_eq!(bytes[0], 1);
        assert_eq!(bytes[bytes.len() - 1], 2);
        assert!(bytes[1..bytes.len() - 1].iter().all(|b| *b == 0));
    });
}

#[test]
fn process_arguments_environment_and_child_exit() {
    let source = include_str!("../fixtures/stdlib/process.cl");
    let run = |cmd: &mut Command| {
        let output = cmd
            .args(["", "café 🌍", "--release", "two words"])
            .env("CLUST_TEST_EMPTY", "")
            .env("CLUST_TEST_VALUE", "café 🌍")
            .env_remove("CLUST_TEST_ABSENT")
            .output()
            .unwrap();
        expect(output, 7, "<>\n<café 🌍>\n<$PATH * a b>\n".as_bytes(), b"");
    };
    programs(source, |p| {
        run(&mut app(p));
        let bad = std::ffi::OsStr::from_bytes(&[255]);
        expect(app(p).arg(bad).output().unwrap(), 9, b"", b"");
    });
    let project = Project::new(source);
    for driver in [None, Some("--by-rust-compile")] {
        run(Command::new(env!("CARGO_BIN_EXE_clust"))
            .current_dir(&project.0)
            .args(driver)
            .args(["run", "main.cl", "--"]));
    }
}

#[test]
fn clocks_checked_durations_logging_and_tests() {
    programs(include_str!("../fixtures/stdlib/clocks.cl"), |p| {
        expect(
            app(p).output().unwrap(),
            0,
            b"",
            b"WARN visible\nERROR failed test intentional\n",
        );
    });
}

#[test]
fn rounded_sleeps_and_cancellation_drop_the_guard_once() {
    programs(include_str!("../fixtures/stdlib/sleep.cl"), |p| {
        expect(app(p).output().unwrap(), 0, b"12", b"");
    });
}

#[test]
fn cat_copies_binary_files_and_stdin() {
    programs(include_str!("../../../examples/cat/main.cl"), |p| {
        let bytes = [0, 255, 13, 10, 128].repeat(5000);
        fs::write(p.0.join("first"), &bytes).unwrap();
        fs::write(p.0.join("last"), b"last").unwrap();
        expect(input(p, &[], &bytes), 0, &bytes, b"");
        let mut expected = bytes;
        expected.extend_from_slice(b"inputlast");
        expect(
            input(p, &["first", "-", "last"], b"input"),
            0,
            &expected,
            b"",
        );
        expect(
            app(p).arg("missing").output().unwrap(),
            1,
            b"",
            b"ERROR cat: not found\n",
        );
    });
}

#[test]
fn wc_keeps_word_state_across_reads() {
    programs(include_str!("../../../examples/wc/main.cl"), |p| {
        expect(input(p, &[], b""), 0, b"0 0 0\n", b"");
        let text = format!("{}\tword\r\nlast", "x".repeat(9000));
        fs::write(p.0.join("words"), text).unwrap();
        expect(app(p).arg("words").output().unwrap(), 0, b"1 3 9011\n", b"");
    });
}

#[test]
fn grep_matches_literal_substrings_across_buffer_boundaries() {
    programs(include_str!("../../../examples/grep/main.cl"), |p| {
        let long = format!("{}a.b🌍\n", "x".repeat(4095));
        let text = format!("{long}axb\na.b");
        let wanted = format!("{long}a.b");
        expect(
            input(p, &["a.b"], text.as_bytes()),
            0,
            wanted.as_bytes(),
            b"",
        );
        expect(input(p, &[""], b"\nabc"), 0, b"\nabc", b"");
        expect(input(p, &["a.b"], b"acb\n"), 1, b"", b"");
        fs::write(p.0.join("words"), &text).unwrap();
        expect(
            app(p).args(["🌍", "words"]).output().unwrap(),
            0,
            long.as_bytes(),
            b"",
        );
        expect(
            app(p).output().unwrap(),
            2,
            b"",
            b"ERROR usage: grep pattern [file]\n",
        );
    });
}

#[test]
fn ls_retries_large_directories_and_rejects_non_utf8_names() {
    programs(include_str!("../../../examples/ls/main.cl"), |p| {
        let dir = p.0.join("entries");
        fs::create_dir(&dir).unwrap();
        let list = || app(p).arg("entries").output().unwrap();
        expect(list(), 0, b"", b"");
        let expected: Vec<_> = (0..100).map(|i| format!("name-{i:03}-🌍")).collect();
        for name in &expected {
            fs::write(dir.join(name), []).unwrap();
        }
        let output = list();
        assert!(output.status.success());
        let text = String::from_utf8(output.stdout).unwrap();
        let mut actual: Vec<_> = text.lines().collect();
        actual.sort_unstable();
        assert_eq!(actual, expected);
        // APFS requires well-formed file names. Linux also exercises raw directory bytes.
        #[cfg(target_os = "linux")]
        {
            fs::write(dir.join(std::ffi::OsStr::from_bytes(&[255])), []).unwrap();
            expect(list(), 1, b"", b"ERROR ls: invalid UTF-8\n");
        }
    });
}

#[test]
fn rust_source_fallback_combines_positional_and_sequential_io() {
    let source = include_str!("../fixtures/stdlib/positional.cl");
    let project = Project::new(source);
    let output = project.run(&["--by-rust-compile", "run", "main.cl", "--", "Clust1"]);
    expect(output, 0, b"", b"");
    assert_eq!(fs::read(project.0.join("sample.txt")).unwrap(), b"Clust1");
}
