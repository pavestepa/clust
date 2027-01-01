use super::*;

pub(super) fn execute_native(
    source: &str,
    release: bool,
    arguments: &[String],
    runtime: Option<&std::ffi::OsStr>,
) -> Result<ExitCode, String> {
    let directory = env::temp_dir().join(format!("clust-run-{}", std::process::id()));
    fs::create_dir(&directory).map_err(|e| format!("cannot create run directory: {e}"))?;
    let directory = RunDirectory(directory);
    let executable = directory.0.join("program");
    build(
        source,
        &executable,
        async_command::Emit::Executable,
        release,
        runtime,
    )?;
    execute_binary(&executable, arguments)
}

pub(super) fn execute_binary(executable: &Path, arguments: &[String]) -> Result<ExitCode, String> {
    let status = Command::new(executable)
        .args(arguments)
        .status()
        .map_err(|e| format!("cannot execute program: {e}"))?;
    Ok(exit_code(status))
}
pub(super) fn exit_code(status: std::process::ExitStatus) -> ExitCode {
    let code = status.code().unwrap_or_else(|| {
        #[cfg(unix)]
        {
            use std::os::unix::process::ExitStatusExt;
            128 + status.signal().unwrap_or(1)
        }
        #[cfg(not(unix))]
        {
            1
        }
    });
    ExitCode::from(code as u8)
}

pub(super) fn build(
    source: &str,
    output: &Path,
    emit: async_command::Emit,
    release: bool,
    runtime: Option<&std::ffi::OsStr>,
) -> Result<(), String> {
    let compiler = env::var_os("CLUST_RUSTC").unwrap_or_else(|| "rustc".into());
    let mut command = Command::new(compiler);
    command
        .args([
            "--edition=2021",
            "--crate-name=clust_generated",
            "-C",
            if release {
                "opt-level=3"
            } else {
                "opt-level=0"
            },
        ])
        .args(match emit {
            async_command::Emit::Executable => vec![],
            async_command::Emit::Object => vec!["--crate-type=lib", "--emit=obj"],
            async_command::Emit::StaticLibrary => vec!["--crate-type=staticlib"],
        });
    if let Some(arg) = runtime {
        command.arg("-C").arg(arg);
    }
    compile(command, "Rust compiler", source, output, &[])
}

pub(super) fn build_llvm(
    ir: &str,
    output: &Path,
    release: bool,
    object: bool,
    link_args: &[std::ffi::OsString],
) -> Result<(), String> {
    let mut command = Command::new(env::var_os("CLUST_CLANG").unwrap_or_else(|| "clang".into()));
    command.args(["-x", "ir", if release { "-O3" } else { "-Og" }]);
    if object {
        command.arg("-c");
    }
    compile(
        command,
        "LLVM compiler driver",
        ir,
        output,
        if object { &[] } else { link_args },
    )
}

pub(super) fn archive_llvm(ir: &str, output: &Path, release: bool) -> Result<(), String> {
    let parent = output
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let dir = parent.join(format!(".clust-archive-{}", std::process::id()));
    fs::create_dir(&dir).map_err(|e| e.to_string())?;
    let dir = RunDirectory(dir);
    let object = dir.0.join("module.o");
    build_llvm(ir, &object, release, true, &[])?;
    let archive = dir.0.join("module.a");
    let status = Command::new(env::var_os("CLUST_AR").unwrap_or_else(|| "ar".into()))
        .arg("rcs")
        .arg(&archive)
        .arg(&object)
        .output()
        .map_err(|e| format!("cannot start archiver: {e}"))?;
    if !status.status.success() {
        return Err(String::from_utf8_lossy(&status.stderr).into_owned());
    }
    fs::rename(archive, output).map_err(|e| e.to_string())
}

fn compile(
    mut command: Command,
    tool: &str,
    source: &str,
    output: &Path,
    link_args: &[std::ffi::OsString],
) -> Result<(), String> {
    let parent = output
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let temporary = parent.join(format!(".clust-{}.output", std::process::id()));
    fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temporary)
        .map_err(|e| e.to_string())?;
    let result = (|| {
        let mut process = command
            .arg("-")
            .args(link_args)
            .arg("-o")
            .arg(&temporary)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|e| format!("cannot start {tool}: {e}"))?;
        let write = process.stdin.take().unwrap().write_all(source.as_bytes());
        let result = process.wait_with_output().map_err(|e| e.to_string())?;
        if !result.status.success() {
            return Err(format!(
                "{tool} failed: {}",
                String::from_utf8_lossy(&result.stderr)
            ));
        }
        write.map_err(|e| e.to_string())?;
        fs::rename(&temporary, output).map_err(|e| e.to_string())
    })();
    let _ = fs::remove_file(&temporary);
    result
}

fn runtime_archive() -> Result<PathBuf, String> {
    let archive = if let Some(path) = env::var_os("CLUST_RUNTIME_LIB") {
        PathBuf::from(path)
    } else {
        env::current_exe()
            .map_err(|e| e.to_string())?
            .with_file_name("libclust_runtime.a")
    };
    if !archive.is_file() {
        return Err(format!("missing prebuilt continuation runtime at {}; install libclust_runtime.a beside clust or set CLUST_RUNTIME_LIB",archive.display()));
    }
    Ok(archive)
}

pub(super) fn rust_runtime_arg() -> Result<std::ffi::OsString, String> {
    let mut arg = std::ffi::OsString::from("link-arg=");
    arg.push(runtime_archive()?);
    Ok(arg)
}

pub(super) fn runtime_link_args() -> Result<Vec<std::ffi::OsString>, String> {
    let mut args = vec![
        "-x".into(),
        "none".into(),
        runtime_archive()?.into_os_string(),
    ];
    #[cfg(unix)]
    args.extend(["-lpthread", "-ldl", "-lm"].map(Into::into));
    #[cfg(target_os = "macos")]
    args.push("-liconv".into());
    Ok(args)
}
