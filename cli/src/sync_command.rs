use super::*;
use clust_core::puro::{Mode, PhysicalPlan};

pub(super) fn execute(
    command: &str,
    input: &Path,
    package: &str,
    project: Option<&project::Project>,
    program_arguments: &[String],
    coli_only: bool,
    options: async_command::BuildOptions,
) -> Result<ExitCode, String> {
    let async_command::BuildOptions {
        release,
        emit,
        output,
        checks,
    } = options;
    if command == "syntax" {
        let text = fs::read_to_string(input).map_err(|e| format!("{}: {e}", input.display()))?;
        let source = Source::new(input.to_string_lossy(), text);
        let parsed = if env!("CARGO_BIN_NAME") == "clust-legacy-test" {
            parse(SourceId(0), &source.text)
        } else {
            parse_application(SourceId(0), &source.text)
        };
        if !parsed.diagnostics.is_empty() {
            return Err(render(&[source], &parsed.diagnostics));
        }
        println!("syntax passed (not a type or ownership check)");
        return Ok(ExitCode::SUCCESS);
    }
    let loaded = if env!("CARGO_BIN_NAME") == "clust-legacy-test" {
        clust_frontend::modules::load_buffers_legacy(input, &Default::default(), parse)
    } else {
        load_application(input, package)
    };
    if !loaded.diagnostics.is_empty() {
        return Err(render(&loaded.sources, &loaded.diagnostics));
    }
    let module = loaded.module.unwrap();
    let (program, verified) =
        clust_core::check::check_verified(&module).map_err(|d| render(&loaded.sources, &d))?;
    for warning in &program.warnings {
        eprintln!("{}", warning.render(&loaded.sources));
    }
    let plan = clust_core::puro::Plan::baseline(&verified);
    let native_io = plan.requires_runtime();
    let mode = if coli_only {
        Mode::Off
    } else {
        match env::var("CLUST_PURO").as_deref() {
            Err(env::VarError::NotPresent) => Mode::default(),
            Ok("optimize") => Mode::Optimize,
            Ok("analyze") => Mode::Analyze,
            Ok("off") => Mode::Off,
            _ => return Err("CLUST_PURO must be off, analyze or optimize".into()),
        }
    };
    let emit_native = || {
        let explain = env::var_os("CLUST_PURO_EXPLAIN").is_some();
        let started = std::time::Instant::now();
        let physical = PhysicalPlan::build(&verified, checks, mode, explain);
        if mode != Mode::Off && env::var_os("CLUST_COMPILER_TIMINGS").is_some() {
            eprintln!("Clust compiler: PURO {:?}", started.elapsed());
        }
        if explain {
            eprint!("{}", physical.explanation);
        }
        physical.emit(&loaded.sources)
    };
    match command {
        "emit-llvm" => print!("{}", emit_native()?.ir),
        "check" => println!("type check passed"),
        "eval" => {
            let main = program.main.ok_or("no main function")?;
            let value =
                clust_core::interpret::execute(&program, main, Vec::new(), checks, 1_000_000)
                    .map_err(|t| {
                        render(
                            &loaded.sources,
                            &[Diagnostic::new(
                                "R0001",
                                format!("reference execution failed: {:?}", t.kind),
                                t.span,
                            )],
                        )
                    })?;
            println!("{value:?}");
        }
        command => {
            let llvm = if matches!(command, "build" | "run") {
                emit_native().ok()
            } else {
                None
            };
            let use_llvm = llvm.is_some();
            let mut link_args: Vec<std::ffi::OsString> = Vec::new();
            let ir = if let Some(module) = llvm {
                if let Some(project) = project {
                    for path in project.library_paths() {
                        link_args.push("-L".into());
                        link_args.push(path.into());
                    }
                }
                if module.runtime && emit == async_command::Emit::Executable {
                    link_args.extend(native::runtime_link_args()?);
                }
                link_args.extend(module.libraries.iter().map(|lib| format!("-l{lib}").into()));
                module.ir
            } else {
                clust_core::rust::emit_with_sources(&program, checks, &loaded.sources)
                    .map_err(|d| render(&loaded.sources, &[d]))?
            };
            let runtime = if !use_llvm
                && command != "emit-rust"
                && emit == async_command::Emit::Executable
                && program.functions.iter().any(|f| {
                    f.foreign_import
                        .as_ref()
                        .is_some_and(|import| import.path.starts_with("clust_std_"))
                }) {
                Some(native::rust_runtime_arg()?)
            } else {
                None
            };
            let runtime = runtime.as_deref();
            if command == "emit-rust" {
                print!("{ir}");
            } else if command == "run" {
                if program.main.is_none() {
                    return Err("executable requires main".into());
                }
                return if let Some(project) = project {
                    let artifact = if use_llvm {
                        build_llvm_project(project, &ir, release, emit, &link_args)?
                    } else if emit != async_command::Emit::Executable {
                        return Err(
                            "project library emission requires LLVM support for this program"
                                .into(),
                        );
                    } else {
                        project.build_rust(&ir, release, native_io, runtime)?
                    };
                    execute_binary(&artifact, program_arguments)
                } else if native_io && !use_llvm {
                    let (_directory, project) = temporary_native_project(input)?;
                    execute_binary(
                        &project.build_rust(&ir, release, true, runtime)?,
                        program_arguments,
                    )
                } else {
                    if use_llvm {
                        let directory =
                            env::temp_dir().join(format!("clust-run-{}", std::process::id()));
                        fs::create_dir(&directory).map_err(|e| e.to_string())?;
                        let directory = RunDirectory(directory);
                        let executable = directory.0.join("program");
                        native::build_llvm(&ir, &executable, release, false, &link_args)?;
                        execute_binary(&executable, program_arguments)
                    } else {
                        execute_native(&ir, release, program_arguments, runtime)
                    }
                };
            } else {
                if emit == async_command::Emit::Executable && program.main.is_none() {
                    return Err("executable requires main".into());
                }
                if native_io && !use_llvm && emit != async_command::Emit::Executable {
                    return Err("native async library emission is not implemented".into());
                }
                let requested_output = output.clone();
                let output = output.unwrap_or_else(|| match emit {
                    async_command::Emit::Executable => input.with_extension(""),
                    async_command::Emit::Object => input.with_extension("o"),
                    async_command::Emit::StaticLibrary => input.with_extension("a"),
                });
                let canonical_output = output.canonicalize().ok();
                if output == input
                    || project.as_ref().is_some_and(|project| {
                        canonical_output.as_ref() == Some(&project.root.join("Clust.toml"))
                    })
                    || loaded.sources.iter().any(|source| {
                        canonical_output
                            .as_ref()
                            .is_some_and(|path| path == Path::new(&source.name))
                    })
                {
                    return Err("output would overwrite source".into());
                }
                if let Some(project) = project {
                    let artifact = if use_llvm {
                        build_llvm_project(project, &ir, release, emit, &link_args)?
                    } else if emit != async_command::Emit::Executable {
                        return Err(
                            "project library emission requires LLVM support for this program"
                                .into(),
                        );
                    } else {
                        project.build_rust(&ir, release, native_io, runtime)?
                    };
                    if let Some(output) = requested_output {
                        if output.canonicalize().ok().as_ref() != Some(&artifact) {
                            fs::copy(&artifact, &output)
                                .map_err(|e| format!("{}: {e}", output.display()))?;
                        }
                        println!("built {}", output.display());
                    } else {
                        println!("built {}", artifact.display());
                    }
                } else {
                    if native_io && !use_llvm {
                        let (_directory, project) = temporary_native_project(input)?;
                        fs::copy(project.build_rust(&ir, release, true, runtime)?, &output)
                            .map_err(|e| format!("{}: {e}", output.display()))?;
                    } else {
                        if use_llvm && emit == async_command::Emit::StaticLibrary {
                            native::archive_llvm(&ir, &output, release)?;
                        } else if use_llvm {
                            native::build_llvm(
                                &ir,
                                &output,
                                release,
                                emit == async_command::Emit::Object,
                                &link_args,
                            )?;
                        } else {
                            build(&ir, &output, emit, release, runtime)?;
                        }
                    }
                    println!("built {}", output.display());
                }
            }
        }
    }
    Ok(ExitCode::SUCCESS)
}

fn build_llvm_project(
    project: &project::Project,
    ir: &str,
    release: bool,
    emit: async_command::Emit,
    link_args: &[std::ffi::OsString],
) -> Result<PathBuf, String> {
    let directory = project
        .root
        .join("target/clust/artifacts")
        .join(if release { "release" } else { "debug" });
    fs::create_dir_all(&directory).map_err(|e| e.to_string())?;
    let output = directory.join(match emit {
        async_command::Emit::Executable => format!("{}{}", project.name, env::consts::EXE_SUFFIX),
        async_command::Emit::Object => format!("{}.o", project.name),
        async_command::Emit::StaticLibrary => format!("lib{}.a", project.name),
    });
    if emit == async_command::Emit::StaticLibrary {
        native::archive_llvm(ir, &output, release)?;
    } else {
        native::build_llvm(
            ir,
            &output,
            release,
            emit == async_command::Emit::Object,
            link_args,
        )?;
    }
    Ok(output)
}

fn temporary_native_project(input: &Path) -> Result<(RunDirectory, project::Project), String> {
    let directory = env::temp_dir().join(format!("clust-native-{}", std::process::id()));
    fs::create_dir(&directory).map_err(|e| e.to_string())?;
    let project = project::Project::standalone(directory.clone(), input.to_path_buf());
    Ok((RunDirectory(directory), project))
}
