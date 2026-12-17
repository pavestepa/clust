# Standard library migration inventory

This inventory tracks the native bootstrap boundary for the [standard library release gate](language-transition.md#standard-library-release-gate). Clust programs do not import the compiler's implementation languages or dependencies. The source algorithm and public API should be Clust; platform-specific operations may remain explicit foreign ABI calls.

The native design proposes a unified `String` and `Array<T>` with compiler-selected representations. The current collection API is `Vec<T>`. A change to its public surface requires a migration design. [Native compiler direction](language-transition.md#native-compiler-direction)

## Existing bundled modules

| Module | Clust implementation | Remaining bootstrap dependency | Task and verification |
| --- | --- | --- | --- |
| `core.option` | Algebraic type, tests and fallback | None beyond the compiler's enum lowering | [Option combinators and cleanup](todo/result-operations.md) |
| `core.result` | Algebraic type and status query | None beyond the compiler's enum lowering | [Error propagation](todo/result-operations.md) |
| `core.math` | Checked `i32` minimum, maximum and clamp | None beyond scalar compiler operations | [Numeric contracts](todo/numeric-library.md) |
| `core.vec` | Growth, indexing, transfer and replacement | Compiler-owned `core.storage` and `core.intrinsic` allocation, moves and drop operations | [Storage policy](todo/portable-collections.md) |
| `core.string` | UTF-8 bytes, character encoding, iteration and equality | `Vec<u8>`, scalar output and byte output | [Unicode and output](todo/text-library.md) |
| `core.weak` | Weak identity handle and callback wrapper | Compiler-managed generation registry and drop integration | [Scoped identity](todo/inherited-weak-identity.md) |
| `core.time` | Timer and yield effect wrappers | Native continuation timer scheduler | [Clock and duration contracts](todo/time-library.md) |
| `core.fs` | Owned file, path conversion, transfer and retry policies | C stream open/descriptor/close FFI; private file request primitives and platform driver | [Streaming file operations](todo/filesystem-streams.md) |
| `core.net` | Owned IPv4 TCP socket state, exact read and all-write policies | Compiler-owned socket setup and request primitives; C close FFI | [Platform networking](todo/networking-library.md) |
| `Task<T>` | Source-visible built-in owner, join, cancellation and descendant draining | MIR suspension lowering and native scheduler | [Owned results](todo/resource-task-results.md) |

The [behavior revision](semantics/behavior.md#shared-t) withdrew the earlier Cell proposal. See [shared state](todo/shared-state.md) and [lexical task groups](todo/task-groups.md) for the corresponding work.

The private storage modules are embedded in `compiler/rust/frontend/src/intrinsic.cl` and `compiler/rust/frontend/src/storage.cl`. Intrinsics are compiler capabilities, not foreign functions available to application source. Each remaining compiler primitive must have an explicit lifetime, failure and cleanup contract.

## Runtime and foreign boundaries

| Component | Present consumer | Removal or retention gate |
| --- | --- | --- |
| `runtime/src/continuation.rs` and workers | Generated native async programs | Keep the scheduler boundary until Clust can represent pinned frames, driver callbacks, cancellation and movable captures. Port platform-independent policy after conformance and performance validation. |
| `runtime/src/io` and `runtime/src/uring` | Native completion and readiness drivers | Preserve owned descriptor leases and buffers. Keep platform ABI calls; replace portable request policy with Clust when the necessary unsafe, layout and synchronization contracts are available. |
| `rustix`, `io-uring` | Compiler-owned platform binding implementation | Audit each native call and replace with explicit ABI or audited minimal platform shim only when equivalent cancellation, error and layout tests pass. |
| `cli/src/interop` and `cli/src/async_program.rs` | Historical mixed-language and Tokio regression runner | No new public consumer. The importer and its Rust parsing dependencies are absent from the default CLI build. Remove the opt-in source and dependencies after the std migration gate. |
| `runtime/src/tokio_support.rs`, Tokio | Historical compatibility tests and performance comparison | Retire the implementation after native structured tasks, channels, mutexes and actor conformance are complete; retain benchmark evidence. |
| C ABI imports in `core.fs` | Bundled std platform calls | Retain or replace with documented platform ABI calls. They are intentionally foreign; they are not Rust source integration. |

The Rust compiler implementation, source generator and build tooling are not standard-library dependencies exposed to applications. Removing Rust as a compiler implementation language is not a delivery requirement of this transition.

## Missing public standard-library modules

See the [library task index](todo/README.md#standard-library-migration), [collection semantics](todo/collection-semantics.md), [shared state](todo/shared-state.md), [channels](todo/channels.md) and [task groups](todo/task-groups.md). The [public API conformance programs](todo/stdlib-conformance.md) determine when [legacy adapters](todo/legacy-adapters.md) can be retired. The bounded file and TCP examples cover only part of the release gate.
