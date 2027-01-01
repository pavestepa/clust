use super::Project;
use std::{env, fs, path::PathBuf, process::Command};
impl Project {
    pub fn build(&self, source: &str, release: bool) -> Result<PathBuf, String> {
        self.build_rust(source, release, false, None)
    }
    pub fn build_native_io(&self, source: &str, release: bool) -> Result<PathBuf, String> {
        self.build_rust(source, release, true, None)
    }
    pub fn build_rust(
        &self,
        source: &str,
        release: bool,
        native_io: bool,
        runtime: Option<&std::ffi::OsStr>,
    ) -> Result<PathBuf, String> {
        self.compile_source(source, release, None, None, native_io, runtime)
            .map(|(path, _)| path)
    }
    #[cfg(feature = "legacy-interop-tests")]
    pub fn compile_mixed(
        &self,
        program: &crate::interop::Mixed,
        release: bool,
        command: &str,
    ) -> Result<(PathBuf, String, fs::File), String> {
        let lock = super::lock::acquire(&self.root.join("target/clust/mixed"))
            .map_err(|e| e.to_string())?;
        let (artifact, source) = self.compile_source(
            &program.rust,
            release,
            Some(command),
            program.native_items.clone(),
            false,
            None,
        )?;
        Ok((artifact, source, lock))
    }
    fn compile_source(
        &self,
        source: &str,
        release: bool,
        mixed_command: Option<&str>,
        native_items: Option<std::ops::Range<usize>>,
        native_io: bool,
        runtime: Option<&std::ffi::OsStr>,
    ) -> Result<(PathBuf, String), String> {
        let mixed = mixed_command.is_some();
        let directory = self.root.join(if mixed {
            "target/clust/mixed"
        } else {
            "target/clust/generated"
        });
        fs::create_dir_all(directory.join("src")).map_err(|e| e.to_string())?;
        #[cfg(feature = "legacy-interop-tests")]
        if mixed {
            super::modules::stage(&self.entry, &directory.join("src"))
                .map_err(|e| e.to_string())?;
        }
        let mut package = toml::Table::new();
        for (key, value) in [
            ("name", self.name.as_str()),
            ("version", "0.1.0"),
            ("edition", "2021"),
        ] {
            package.insert(key.into(), toml::Value::String(value.into()));
        }
        let mut manifest = toml::Table::new();
        if mixed {
            package.insert("autobins".into(), false.into());
            let mut bin = toml::Table::new();
            bin.insert("name".into(), self.name.clone().into());
            bin.insert("path".into(), "src/main.rs".into());
            manifest.insert("bin".into(), toml::Value::Array(vec![bin.into()]));
        }
        manifest.insert("package".into(), toml::Value::Table(package));
        manifest.insert("workspace".into(), toml::Value::Table(toml::Table::new()));
        manifest.insert(
            "dependencies".into(),
            toml::Value::Table(self.dependencies.clone()),
        );
        if native_io {
            // These are compiler-owned implementation dependencies, independent
            // of the application manifest and its FFI library declarations.
            let target: toml::Table = r#"
[target.'cfg(any(target_os = "linux", target_os = "macos"))'.dependencies]
rustix = { version = "=1.1.6", features = ["net", "event", "fs"] }
[target.'cfg(target_os = "linux")'.dependencies]
io-uring = "=0.7.15"
"#
            .parse()
            .map_err(|error: toml::de::Error| error.to_string())?;
            manifest.insert("target".into(), target["target"].clone());
        }
        if let Some(checked) = self.async_overflow {
            let mut profiles = toml::Table::new();
            for name in ["dev", "release"] {
                let mut profile = toml::Table::new();
                profile.insert("overflow-checks".into(), checked.into());
                profiles.insert(name.into(), toml::Value::Table(profile));
            }
            manifest.insert("profile".into(), toml::Value::Table(profiles));
        }
        fs::write(directory.join("Cargo.toml"), manifest.to_string()).map_err(|e| e.to_string())?;
        fs::write(directory.join("src/main.rs"), source).map_err(|e| e.to_string())?;
        let target = if mixed {
            directory.join("artifacts")
        } else {
            self.root.join("target/clust/artifacts")
        };
        let rustc_args = !mixed && (!self.library_paths.is_empty() || runtime.is_some());
        let mut command =
            Command::new(env::var_os("CLUST_CARGO").unwrap_or_else(|| "cargo".into()));
        command
            .args([
                if matches!(mixed_command, Some("check" | "emit-rust")) {
                    "check"
                } else if rustc_args {
                    "rustc"
                } else {
                    "build"
                },
                "--offline",
                "--manifest-path",
            ])
            .arg(directory.join("Cargo.toml"))
            .arg("--target-dir")
            .arg(&target);
        if release {
            command.arg("--release");
        }
        if let Some(compiler) = env::var_os("CLUST_RUSTC") {
            command.env("RUSTC", compiler);
        }
        if rustc_args {
            command.arg("--");
            if let Some(arg) = runtime {
                command.arg("-C").arg(arg);
            }
            for path in &self.library_paths {
                let mut argument = std::ffi::OsString::from("native=");
                argument.push(path);
                command.arg("-L").arg(argument);
            }
        }
        #[cfg(not(feature = "legacy-interop-tests"))]
        let _ = native_items;
        let code = source.to_owned();
        #[cfg(feature = "legacy-interop-tests")]
        let mut code = code;
        if mixed {
            #[cfg(feature = "legacy-interop-tests")]
            {
                if let Some(range) = native_items {
                    let items = crate::interop::metadata::lower(
                        &directory.join("Cargo.toml"),
                        &target,
                        &source[range.clone()],
                        release,
                    )?;
                    code.replace_range(range, &items);
                    fs::write(directory.join("src/main.rs"), &code).map_err(|e| e.to_string())?;
                }
                command.arg("--message-format=json");
                crate::interop::adapt::build(
                    &mut command,
                    &directory.join("src/main.rs"),
                    &mut code,
                )?;
            }
            #[cfg(not(feature = "legacy-interop-tests"))]
            unreachable!("legacy mixed build is not compiled");
        } else {
            let output = command
                .output()
                .map_err(|e| format!("cannot start Cargo: {e}"))?;
            if !output.status.success() {
                return Err(format!(
                    "Cargo build failed: {}",
                    String::from_utf8_lossy(&output.stderr)
                ));
            }
        }
        Ok((
            target
                .join(if release { "release" } else { "debug" })
                .join(format!("{}{}", self.name, env::consts::EXE_SUFFIX)),
            code,
        ))
    }
}
