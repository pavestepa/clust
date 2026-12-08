# Compiler architecture

Normative sources, in order of precedence: [SPEC.md](../SPEC.md), the [language transition](language-transition.md); current plan and status: [native compiler checkpoints](native-compiler-checkpoints.md). This document refines them for its topic.

The table maps the current implementation. The [production design](language-transition.md#native-compiler-direction) adds representation planning before concrete lowering and selects LLVM for direct native compilation. After COLI chooses storage and establishes cleanup, the backend emits LLVM IR with explicit lifetimes and alias information only where Clust can prove the corresponding guarantees. LLVM optimizes that IR and emits target object files for linking. Release pipeline choices prioritize measured application performance while keeping the same Clust source.

| Boundary | Input and result | Implementation guide |
| --- | --- | --- |
| Frontend | Source text and reachable modules → AST with resolved names and original spans | [Frontend](../compiler/frontend/src/README.md) |
| Semantic checking | AST → checked program with specialized calls and access contracts | [Checker](../compiler/core/src/check/README.md) |
| Shared entities | Type, value, function, expression and foreign call definitions used by compiler passes | [Entities](../compiler/core/src/entities/README.md) |
| Ownership | Lowered control flow → loan and initialization diagnostics. Return contracts and storage writes also feed the checker’s inference loop | [COLI](../compiler/core/src/mir/coli/README.md), [MIR](../compiler/core/src/mir/README.md) |
| Native backend | Verified MIR → textual LLVM IR, optimized and linked by Clang | [LLVM emitter](../compiler/core/src/llvm.rs) |
| Bootstrap fallback | Verified MIR → standalone Rust source for programs outside LLVM coverage (removed at checkpoint 7) | [Rust emission](../compiler/core/src/rust/README.md) |
| Host tools | Source or Clust.toml → check, evaluation, native binary or generated source | [CLI](../cli/src/README.md) |
| Runtime | Allocation, scope cleanup, native continuations, task stealing and platform I/O | [Runtime](../runtime/src/README.md) |

The main compiler owns the synchronous and asynchronous semantic decisions. HIR and MIR interpreters provide independent execution checks of the supported reference subset. Native applications use explicit FFI for foreign libraries. The separate Tokio and mixed Rust lowering is confined to the historical runner.

The native continuation path uses the main checked MIR: suspension inference marks selected entries, liveness determines retained values, and the LLVM emitter generates resume functions with stable owner-local frames. Spawn, join, cancellation and I/O submission still use the Rust emitter, which generates typed scalar or stable owner-local resource frames. Synchronous entries remain ordinary calls. The runtime phase protocol accepts task-scoped, owned I/O requests through io_uring/epoll or kqueue/poll; bundled file and TCP APIs use it. Descendant scopes drain before a task result is published. A work-stealing pool executes only the complete call graph of proven scalar synchronous tasks. See [native continuation runtime](native-continuations.md) for its limits and legacy comparison.

Use the feature owner for a new operation. Source syntax belongs in the frontend, its typed representation in entities, access and transfer rules in the checker and MIR, and its physical representation in the backend. The existing public HIR module re-exports shared entities. Introducing a second copy of a type would break compatibility and require conversion work in hot paths.

Keep concrete data structures and static calls across internal module boundaries. A Rust source module introduces a namespace without requiring a service object, heap allocation or dynamic dispatch. Aim for 200 nonblank, noncomment lines per implementation file. When a pass grows, extract a complete operation with its inputs and outputs. A single exhaustive verifier or instruction match may exceed the target while its operations still share one set of invariants.

Validation uses `cargo test --workspace --locked --offline`, `cargo fmt --all -- --check` and `cargo clippy --workspace --all-targets --all-features --locked --offline -- -D warnings`. The [implementation status](implementation-status.md) documents tested language behavior.

## Historical mixed Rust applications

The opt-in historical [native importer](../cli/src/interop/README.md) resolves mixed modules,
reads post-expansion signatures and feeds borrow modes into COLI and Clust
parameter inference. Cargo and rustc verify each compiled application. Mixed
builds serialize writes to their generated package and release the lock as
soon as a compiled program starts. Native Rust types keep their Rust layouts
and destructors. [Supported representations and examples](rust-interop.md)

## Size profile

The 200-line guideline above is a design target, not an enforced build limit. File counts change with every checkpoint and are not recorded here.
