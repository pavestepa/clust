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
Defaults: native Clust compiler, PURO enabled, current project if input omitted.
CLUST_PURO=optimize|analyze|off controls target planning.
CLUST_PURO_EXPLAIN=1 prints planning decisions to stderr.
CLUST_SEMANTIC=s0 through s6 enables experimental native planning (default off).";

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
