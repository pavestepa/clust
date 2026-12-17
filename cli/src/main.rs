#[cfg(feature = "legacy-interop-tests")]
use clust::async_program;
use clust::project;
use clust_frontend::{
    modules::load_application,
    parser::{parse, parse_application},
    source::{Diagnostic, Source, SourceId},
};
mod async_command;
#[cfg(feature = "legacy-interop-tests")]
mod mixed_command;
mod selection;
mod sync_command;
use clust_semantics::OverflowChecks;
use std::{
    env, fs,
    io::Write,
    path::{Path, PathBuf},
    process::{Command, ExitCode, Stdio},
};

fn main() -> ExitCode {
    #[cfg(feature = "legacy-interop-tests")]
    if let Some(tool) = env::var_os("CLUST_METADATA_RUSTDOC")
        .filter(|_| env!("CARGO_BIN_NAME") == "clust-legacy-test")
    {
        return match clust::interop::metadata::rustdoc(&tool) {
            Ok(status) => ExitCode::from(status.code().unwrap_or(1) as u8),
            Err(error) => {
                eprintln!("{error}");
                ExitCode::FAILURE
            }
        };
    }
    match run() {
        Ok(code) => code,
        Err(message) => {
            eprintln!("{message}");
            ExitCode::FAILURE
        }
    }
}
fn render(sources: &[Source], errors: &[Diagnostic]) -> String {
    errors
        .iter()
        .map(|d| d.render(sources))
        .collect::<Vec<_>>()
        .join("\n")
}
fn run() -> Result<ExitCode, String> {
    let legacy_test =
        cfg!(feature = "legacy-interop-tests") && env!("CARGO_BIN_NAME") == "clust-legacy-test";
    let selection = selection::Selection::parse(env::args_os().skip(1));
    let args = selection.args;
    if args.is_empty() || args == ["--help"] {
        println!("{}", selection::HELP);
        return Ok(ExitCode::SUCCESS);
    }
    let rust = legacy_test || selection.rust;
    if args == ["--version"] {
        let version = env!("CARGO_PKG_VERSION");
        if rust {
            println!("clust {version} (development, Rust)");
        } else {
            println!(
                "clust {version} (development, native Clust, bootstrap {})",
                clust_native::PLAN
            );
        }
        return Ok(ExitCode::SUCCESS);
    }
    // Reference evaluation and Rust text emission have no native equivalent.
    // Never retry a failed native application command on another compiler.
    if !rust && args[0] != "eval" && args[0] != "emit-rust" {
        return clust_native::run(&args, selection.coli_only).map(ExitCode::from);
    }
    let mut args = args
        .into_iter()
        .map(|arg| {
            arg.into_string()
                .map_err(|_| "the Rust compiler requires UTF-8 arguments")
        })
        .collect::<Result<Vec<_>, _>>()?;
    if args.len() == 1 || args.get(1).is_some_and(|arg| arg.starts_with('-')) {
        args.insert(1, ".".into());
    }
    if args.len() < 2
        || ![
            "syntax",
            "check",
            "eval",
            "emit-llvm",
            "emit-rust",
            "build",
            "run",
        ]
        .contains(&args[0].as_str())
    {
        return Err("invalid command; use --help".into());
    }
    let mut release = false;
    let mut override_checks = None;
    let mut emit = async_command::Emit::Executable;
    let mut output = None;
    let mut package = "app".to_owned();
    let mut explicit_package = false;
    let mut index = 2;
    let mut program_arguments = &args[args.len()..];
    while index < args.len() {
        match args[index].as_str() {
            "--" if args[0] == "run" => {
                program_arguments = &args[index + 1..];
                break;
            }
            "--release" => release = true,
            "--overflow-checks=on" => override_checks = Some(OverflowChecks::Checked),
            "--overflow-checks=off" => override_checks = Some(OverflowChecks::Wrapping),
            "--emit=object" if args[0] == "build" => emit = async_command::Emit::Object,
            "--emit=staticlib" if args[0] == "build" => emit = async_command::Emit::StaticLibrary,
            "-o" if args[0] == "build" => {
                index += 1;
                output = Some(PathBuf::from(args.get(index).ok_or("-o requires a path")?));
            }
            option if option.starts_with("--package-name=") => {
                explicit_package = true;
                package = option[15..].into();
                if package.is_empty() {
                    return Err("package name cannot be empty".into());
                }
            }
            option => return Err(format!("unknown option '{option}'")),
        }
        index += 1;
    }
    #[cfg(feature = "legacy-interop-tests")]
    let project = if legacy_test {
        project::Project::resolve_legacy(Path::new(&args[1]))?
    } else {
        project::Project::resolve(Path::new(&args[1]))?
    };
    #[cfg(not(feature = "legacy-interop-tests"))]
    let project = project::Project::resolve(Path::new(&args[1]))?;
    let input = project
        .as_ref()
        .map_or_else(|| PathBuf::from(&args[1]), |project| project.entry.clone());
    if let Some(project) = &project {
        if !explicit_package {
            package = project.name.clone();
        }
        if legacy_test && emit != async_command::Emit::Executable {
            return Err("library emission requires a source file input".into());
        }
    }
    let checks = override_checks.unwrap_or(OverflowChecks::Checked);
    let text = fs::read_to_string(&input).map_err(|e| format!("{}: {e}", input.display()))?;
    if !legacy_test {
        clust::application::reject_application_rust(&input, &text, project.as_ref())?;
    }
    #[cfg(feature = "legacy-interop-tests")]
    if let Some(mixed) = if legacy_test {
        clust::interop::compile(&input, &text, project.as_ref(), checks)?
    } else {
        None
    } {
        return mixed_command::execute(
            &args[0],
            &input,
            project,
            mixed,
            program_arguments,
            async_command::BuildOptions {
                release,
                emit,
                output,
                checks,
            },
        );
    }
    #[cfg(feature = "legacy-interop-tests")]
    if let Some(source) = if legacy_test {
        async_program::compile(&text)?
    } else {
        None
    } {
        return async_command::execute(
            &args[0],
            &input,
            args[1].ends_with(".cl"),
            project,
            &source,
            program_arguments,
            async_command::BuildOptions {
                release,
                emit,
                output,
                checks,
            },
        );
    }
    sync_command::execute(
        &args[0],
        &input,
        &package,
        project.as_ref(),
        program_arguments,
        selection.coli_only,
        async_command::BuildOptions {
            release,
            emit,
            output,
            checks,
        },
    )
}

/// Keep run artifacts separate from source files, even when compilation fails.
struct RunDirectory(PathBuf);
impl Drop for RunDirectory {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

mod native;
use self::native::build;
use self::native::execute_binary;
use self::native::execute_native;
