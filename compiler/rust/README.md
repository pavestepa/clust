# Rust bootstrap and fallback

Cargo builds these crates to bootstrap the [primary compiler](../README.md). The language server also uses them for analysis. To select this implementation explicitly, run `clust --by-rust-compile build app.cl`. Add `--coli-only` for an application with PURO disabled. The reference commands `eval` and `emit-rust` always use Rust.

| Directory | Role |
| --- | --- |
| [frontend](frontend/README.md) | Source locations, lexer, parser, module loading and bundled capabilities |
| [semantics](semantics/README.md) | Integer operations, layouts and storage rules |
| [core](core/README.md) | Checking, HIR, MIR, COLI, reference interpreters, PURO, LLVM and Rust source emission |

The [Rust command driver](../../cli/src/sync_command.rs) tries LLVM for builds and runs before using generated Rust where supported. Application Rust imports remain retired. For direct backend comparisons use `emit-llvm` on both implementations.
