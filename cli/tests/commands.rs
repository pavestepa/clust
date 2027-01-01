use std::{
    fs,
    path::PathBuf,
    process::{Command, Output},
    sync::atomic::{AtomicUsize, Ordering},
};
static NEXT: AtomicUsize = AtomicUsize::new(0);

struct Project(PathBuf);
impl Project {
    fn new(source: &str) -> Self {
        let path = std::env::temp_dir().join(format!(
            "clust-cli-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir(&path).unwrap();
        fs::write(path.join("main.cl"), source).unwrap();
        Self(path)
    }
    fn run(&self, args: &[&str]) -> Output {
        Command::new(env!("CARGO_BIN_EXE_clust"))
            .current_dir(&self.0)
            .args(args)
            .output()
            .unwrap()
    }
    #[cfg(feature = "legacy-interop-tests")]
    fn run_legacy(&self, args: &[&str]) -> Output {
        Command::new(env!("CARGO_BIN_EXE_clust-legacy-test"))
            .current_dir(&self.0)
            .args(args)
            .output()
            .unwrap()
    }
}
impl Drop for Project {
    fn drop(&mut self) {
        fs::remove_dir_all(&self.0).unwrap();
    }
}

#[path = "commands/captures_and_weak_callbacks.rs"]
mod captures_and_weak_callbacks;
#[path = "commands/destructor_traces.rs"]
mod destructor_traces;
#[path = "commands/published_examples_and_benchmarks.rs"]
mod published_examples_and_benchmarks;
#[path = "commands/run_compiles_clust_syntax.rs"]
mod run_compiles_clust_syntax;
#[path = "commands/scalar_output_and_assertions.rs"]
mod scalar_output_and_assertions;

#[cfg(feature = "legacy-interop-tests")]
#[path = "commands/mixed.rs"]
mod mixed;
#[path = "commands/native_continuations.rs"]
mod native_continuations;
#[path = "commands/puro_bytes.rs"]
mod puro_bytes;

#[path = "commands/puro_regions.rs"]
mod puro_regions;

#[path = "commands/managed_vectors.rs"]
mod managed_vectors;

#[path = "commands/puro_trials.rs"]
mod puro_trials;
#[path = "commands/semantic.rs"]
mod semantic;

#[path = "commands/system_pointers.rs"]
mod system_pointers;

#[path = "commands/stdlib.rs"]
mod stdlib;

#[cfg(any(target_os = "linux", target_os = "macos"))]
#[path = "commands/stdlib_system.rs"]
mod stdlib_system;

#[cfg(any(target_os = "linux", target_os = "macos"))]
#[path = "commands/stdlib_sync.rs"]
mod stdlib_sync;

#[cfg(any(target_os = "linux", target_os = "macos"))]
#[path = "commands/stdlib_network.rs"]
mod stdlib_network;

#[cfg(any(target_os = "linux", target_os = "macos"))]
#[path = "commands/stdlib_extended.rs"]
mod stdlib_extended;
