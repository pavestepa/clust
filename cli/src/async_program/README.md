# async_program

This document describes the Foundation 1.0 profile or its implementation. The [language transition](../../../docs/language-transition.md) governs new language, std and runtime work.

Historical regression path only: parse the retired async source subset, infer function parameter contracts and emit Rust for Tokio. Command execution handles temporary projects and Cargo artifacts. Ordinary Clust async programs pass through the unified MIR continuation lowering.

Module entry: [async_program](../async_program.rs).

| Source | Responsibilities or entry points |
| --- | --- |
| [borrows](borrows.rs) | Infer borrow contracts, then let Rust track each loan inside the generated future. |
| [command](../async_command.rs) | `BuildOptions`, `execute` |

Further reading: [borrows](borrows/README.md).
