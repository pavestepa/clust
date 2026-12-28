//! Parse compiler controls once, before either implementation sees the command.
use std::ffi::OsString;

#[derive(Default)]
pub(super) struct Selection {
    pub rust: bool,
    pub coli_only: bool,
    pub args: Vec<OsString>,
}

impl Selection {
    pub fn parse(args: impl IntoIterator<Item = OsString>) -> Self {
        let mut selection = Self::default();
        let mut args = args.into_iter();
        while let Some(arg) = args.next() {
            if arg == "--" {
                selection.args.push(arg);
                selection.args.extend(args);
                break;
            } else if arg == "-o" {
                selection.args.push(arg);
                selection.args.extend(args.next());
            } else if arg == "--by-rust-compile" {
                selection.rust = true;
            } else if arg == "--coli-only" {
                selection.coli_only = true;
            } else {
                selection.args.push(arg);
            }
        }
        selection
    }
}

pub(super) const HELP: &str = "Clust 0.1 development
Usage: clust [flags] <command> [file.cl|project-directory|Clust.toml] [options]
Native commands: syntax, check, emit-llvm, build, run
Reference commands (Rust): eval, emit-rust
  --coli-only          Disable PURO for the application (overrides CLUST_PURO)
  --by-rust-compile    Use the Rust compiler implementation
  --release  --overflow-checks=on|off  --package-name=app
Build: --emit=object | --emit=staticlib -o <output>
Run: [-- <program arguments>]
Defaults: native Clust compiler, PURO with A8.4 semantic planning, current project if input omitted.
CLUST_PURO=optimize|analyze|off controls target planning.
CLUST_PURO_EXPLAIN=1 prints planning decisions to stderr.
CLUST_SEMANTIC accepts a8.4 (default), off (previous PURO), s0 through s6, u0 through u3, v0 through v3, a0 through a8, a8.2, a8.3, f0 through f3.
CLUST_SEMANTIC_CACHE optionally names an existing directory for A8.4 conditional summaries. Caching is disabled by default.
The A stages use LIRA, SEAL and ARCO for semantic planning. F0 adds checked service plans. F1 enables private point storage.
F2 offers direct byte transfers. F3 prices transfers by target, direction and buffered work.
A4 adds paired lengths and strides to F3. A5 tracks helper effects. A6 prices reductions and private work lists.
A7 keeps wide work lists and the earlier dynamic reduction guard. Short-only callers can omit dispatch.
A8 checks loop fragments separately from the computation consuming their results.
A8.2 checks internal loop entries and reconstructs observed final counters.
A8.3 composes disjoint regions. A8.4 prices code growth and shares identical reductions.";

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn output_name_and_program_arguments_are_opaque() {
        let args = ["build", "main.cl", "-o", "--coli-only", "--by-rust-compile"];
        let selection = Selection::parse(args.map(OsString::from));
        assert!(selection.rust && !selection.coli_only);
        assert_eq!(selection.args, args[..4]);

        let args = ["run", ".", "--", "--coli-only", "--by-rust-compile"];
        let selection = Selection::parse(args.map(OsString::from));
        assert!(!selection.rust && !selection.coli_only);
        assert_eq!(selection.args, args);
    }
}
