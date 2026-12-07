use super::*;

pub(super) fn execute(
    command: &str,
    input: &Path,
    package: &str,
    project: Option<&project::Project>,
    program_arguments: &[String],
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
        let parsed = parse(SourceId(0), &source.text);
        if !parsed.diagnostics.is_empty() {
            return Err(render(&[source], &parsed.diagnostics));
        }
        println!("syntax passed (not a type or ownership check)");
        return Ok(ExitCode::SUCCESS);
    }
    let loaded = if env!("CARGO_BIN_NAME") == "clust-legacy-test" {
        clust_frontend::modules::load_buffers_legacy(input, &Default::default(), parse)
    } else {
        load(input, package)
    };
    if !loaded.diagnostics.is_empty() {
        return Err(render(&loaded.sources, &loaded.diagnostics));
    }
    let module = loaded.module.unwrap();
    let program =
        clust_core::check::check_clust(&module).map_err(|d| render(&loaded.sources, &d))?;
    let mir = clust_core::mir::lower(&program);
    let native_io = clust_core::mir::suspension::requires_runtime(
        &mir,
        &clust_core::mir::suspension::infer(&mir),
    );
    match command {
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
            let ir = clust_core::rust::emit_with_sources(&program, checks, &loaded.sources)
                .map_err(|d| render(&loaded.sources, &[d]))?;
            if command == "emit-rust" {
                print!("{ir}");
            } else if command == "run" {
                if program.main.is_none() {
                    return Err("executable requires main".into());
                }
                return if let Some(project) = project {
                    let artifact = if native_io {
                        project.build_native_io(&ir, release)?
                    } else {
                        project.build(&ir, release)?
                    };
                    execute_binary(&artifact, program_arguments)
                } else if native_io {
                    let (_directory, project) = temporary_native_project(input)?;
                    execute_binary(&project.build_native_io(&ir, release)?, program_arguments)
                } else {
                    execute_native(&ir, release, program_arguments)
                };
            } else {
                if emit == async_command::Emit::Executable && program.main.is_none() {
                    return Err("executable requires main".into());
                }
                if native_io && emit != async_command::Emit::Executable {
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
                    let artifact = if native_io {
                        project.build_native_io(&ir, release)?
                    } else {
                        project.build(&ir, release)?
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
                    if native_io {
                        let (_directory, project) = temporary_native_project(input)?;
                        fs::copy(project.build_native_io(&ir, release)?, &output)
                            .map_err(|e| format!("{}: {e}", output.display()))?;
                    } else {
                        build(&ir, &output, emit, release)?;
                    }
                    println!("built {}", output.display());
                }
            }
        }
    }
    Ok(ExitCode::SUCCESS)
}

fn temporary_native_project(input: &Path) -> Result<(RunDirectory, project::Project), String> {
    let directory = env::temp_dir().join(format!("clust-native-{}", std::process::id()));
    fs::create_dir(&directory).map_err(|e| e.to_string())?;
    let project = project::Project::standalone(directory.clone(), input.to_path_buf());
    Ok((RunDirectory(directory), project))
}
