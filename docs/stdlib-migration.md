# Standard library migration inventory

This inventory tracks the native bootstrap boundary for the [standard library release gate](language-transition.md#standard-library-release-gate). Clust programs do not import the compiler's implementation languages or dependencies. The source algorithm and public API should be Clust; platform-specific operations may remain explicit foreign ABI calls.

The native design proposes a unified `String` and `Array<T>` with compiler-selected representations. The current collection API is `Vec<T>`. A change to its public surface requires a migration design. [Native compiler direction](language-transition.md#native-compiler-direction)

## Existing bundled modules

| Module | Clust implementation | Remaining bootstrap dependency | Replacement and verification |
| --- | --- | --- | --- |
| `core.option` | Algebraic type, tests and fallback | None beyond the compiler's enum lowering | Expand combinators and test resource payloads and cleanup. |
| `core.result` | Algebraic type and status query | None beyond the compiler's enum lowering | Add mapping and error propagation facilities after callable effects are stable. |
| `core.math` | Checked `i32` minimum, maximum and clamp | None beyond scalar compiler operations | Extend generic numeric contracts and validate boundary values in both arithmetic modes. |
| `core.vec` | Growth, indexing, transfer and replacement | Compiler-owned `core.storage` and `core.intrinsic` allocation, moves and drop operations | Preserve checked ownership while porting portable storage algorithms; retain only verified raw allocation/layout primitives. Compare growth, failure and destructor order. |
| `core.string` | UTF-8 bytes, character encoding, iteration and equality | `Vec<u8>`, scalar output and byte output | Port formatting and Unicode algorithms in Clust; provide a portable output stream contract. Test invalid input, allocation failure and UTF-8 preservation. |
| `core.weak` | Weak identity handle and callback wrapper | Compiler-managed generation registry and drop integration | Preserve expiration-before-destruction, scoped loans and identity reuse under the scheduler. Do not expose a raw registry pointer. |
| `core.time` | Timer and yield effect wrappers | Native continuation timer scheduler | Define monotonic clock and duration APIs. Preserve timer cancellation and overflow behavior; platform clocks stay behind a native boundary. |
| `core.fs` | Owned file, path conversion, transfer and retry policies | C stream open/descriptor/close FFI; private file request primitives and platform driver | Extend open/error/metadata and streaming contracts; maintain descriptor and buffer ownership through cancellation. Run the same corpus against every native backend. |
| `core.net` | Owned IPv4 TCP socket state, exact read and all-write policies | Compiler-owned socket setup and request primitives; C close FFI | Port socket setup behind an explicit platform ABI; add address families, UDP, DNS and portable diagnostics. Retain the cancellation and descriptor lifetime contracts. |
| `core.cell` (planned) | Not implemented. Generic `Cell<T>` class with one public field `val: T`, for shared mutable state under the [Cell<T> decision](decisions/value-and-class-semantics.md#cellt) | None: an ordinary Clust class, plus a checker rule for shared writes | Tracked in the [checkpoints](native-compiler-checkpoints.md#tracked-language-surface-changes). Test shared writes within a task and that a non-escaping cell needs no heap allocation. |
| `Task<T>` | Source-visible built-in owner, join, cancellation and descendant draining | MIR suspension lowering and native scheduler | Add resource results and explicit lexical task groups, prove inter-worker mobility and migrate portable orchestration into Clust when the language can express it. |

The private storage modules are embedded in `compiler/frontend/src/intrinsic.cl` and `compiler/frontend/src/storage.cl`. Intrinsics are compiler capabilities, not foreign functions available to application source. Each remaining compiler primitive must have an explicit lifetime, failure and cleanup contract.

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

Extend the initial TCP API and deliver process and environment access, streaming I/O, formatting and parsing, general iteration and collections, synchronization and channels, explicit task groups, testing and portable platform errors. For every API, classify effect, owner, loan, error, resource lifetime, platform support and benchmark expectations. The required end-to-end conformance programs remain a CLI text processor, a concurrent TCP service and a filesystem pipeline using only public APIs. The bounded file and TCP examples demonstrate subsets, not the complete release gate.
