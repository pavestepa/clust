# cli

Resolve the command, source or manifest, select the appropriate compiler path and build or execute the resulting program. The default application commands enter the [Clust compiler](../../compiler/README.md) through the [bootstrap library](../../compiler/bootstrap/src/lib.rs). The Rust implementation provides reference commands and explicit fallback.

| Source | Responsibilities or entry points |
| --- | --- |
| [async_program](async_program.rs) | Historical Tokio lowering; unavailable to ordinary applications. |
| [selection](selection.rs) | Separate compiler and optimizer options from paths and child arguments before dispatch. |
| [main](main.rs) | `main`, `render`, `run`, `RunDirectory`, `drop` |
| [interop](interop/README.md) | Historical mixed module resolver and Rust adapter. |
| [sync_command](sync_command.rs), [mixed_command](mixed_command.rs) | Run the Rust fallback and isolated historical mixed commands. |
| [native](native.rs) | `execute_native`, `execute_binary`, `build` |
| [project](project.rs) | Minimal application manifests and Cargo-backed native builds. |

Further reading: [async_program](async_program/README.md), [native](native/README.md), [project](project/README.md).
