# Clust CLI

[main.rs](src/main.rs) selects the [Clust compiler](../compiler/README.md) by default. Use `--by-rust-compile` to select the Rust implementation and `--coli-only` to disable PURO for the input program. The options can be combined. Arguments after `run ... --` belong to the child process.

See the [command guide](../docs/cli.md) and [source map](src/README.md).
