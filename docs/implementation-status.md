# Implementation Status

This document describes the Foundation 1.0 profile or its implementation. The [language transition](language-transition.md) governs new language, std and runtime work.

## Transition baseline

The compiler now accepts `*T`, `var *T`, postfix `expr.*`, and `unsafe* { ... }` for plain-data pointer access. Address formation with `&` and `&var` and raw dereference require an explicit unsafe scope. Named functions and methods accept colon result types. [Runnable pointer example](../examples/unsafe/main.cl).

The colon result form supports explicit `: async T` and `: async` effects, propagated by MIR suspension analysis. Typed lambdas, explicit `var` capture access and higher-order callable effects are implemented for the verified native dispatch subset. Local owners can be promoted with `var owner;`; promotion is lexical and overlapping live exclusive loans are rejected by COLI. Later writes also respect shared loans.

The application CLI and editor reject direct Rust imports, mixed Rust modules, Cargo dependencies, and legacy await syntax. Bundled library source identity controls the bootstrap exception. Historical Rust and Tokio tests use the separate opt-in `legacy-interop-tests` runner; the default CLI build excludes the legacy importer, Rust parser and Tokio dependency graph. C imports accept scalar and raw pointer ABI values, require an unsafe call scope, and support linked libraries via manifest search paths. C exports support synchronous static-library builds. Synchronous foreign calls may run in native async programs, subject to raw-pointer liveness restrictions. See [FFI](ffi.md) for the remaining ABI boundaries.

Generated async programs select io_uring/epoll on Linux and kqueue/poll on macOS, with an explicit selection and diagnostic option. `core.fs` provides owned file handles with bounded offset reads and writes; `core.net` provides owned IPv4 TCP listeners and streams with cancellable accept, connect, receive and send. Native `spawn`, consuming `Task.join()` and cooperative `Task.cancel()` support plain-data results and eligible owned arguments. Task completion drains its descendant scopes before publishing the result. A work-stealing pool executes proven synchronous scalar-only tasks; resource and suspending frames remain owner-local. The frame placement analysis chooses stack slots, bounded frame arenas or heap storage for eligible classes. General lexical task groups, resource task results, phase mobility and additional placement classes remain pending.

The [delivery gates](language-transition.md#implementation-sequence-and-exit-criteria) define the remaining work. The target example corpus is tracked [separately from executable regression inputs](../examples/README.md); target-only APIs are not validated by passing the runnable corpus.

The workspace contains `clust-frontend`, `clust-semantics`, `clust-core`, `clust` and `clust-runtime`. It builds independently from this checkout. The CLI accepts the syntax described in [Clust syntax](syntax.md).

## Implemented and Exercised

| Area | Current behavior | Evidence |
| --- | --- | --- |
| Frontend | Source locations, ASCII identifiers, UTF-8 literals, comments, one parser, Rust-style mod/use declarations, dotted paths and module visibility | Frontend suites; module path, privacy and re-export integration tests |
| Constructors | Explicit always-public `new`, definite field initialization, branch-aware exactly-once base construction | Construction contracts and partial cleanup tests |
| Inheritance | Embedded bases, private lexical access, implicit public overrides, super calls, complete derived payloads | `class_bases`; `clust_animals` |
| Class polymorphism | Borrowed/mutable parameters, owning returns/fields/Vec elements, actual-class dispatch and identity | `class_bases`; `clust_weak_identity` |
| Interfaces | Static parameters and bounds, audited defaults, dynamic interfaces with concrete type arguments | Interface/default suites; `clust_dynamic` |
| Generics and enums | Monomorphized type/const generics, uniform generic inheritance, interface bounds, exhaustive match, Option and Result | Generic/enum suites; `clust_results` |
| Ownership | Inferred ownership and borrowed entries/results, liveness, exclusivity, storage contracts and checked escapes | Ownership, effect, view, storage and destructor suites |
| Closures | Function literals, noncapturing function values, read-only/owning captures, owned mutable capture, scoped mutable local capture | `clust_closures`; `clust_captures`; negative CLI tests |
| Weak references | Nonowning generation-checked identity, scoped read-only access, expiration before destruction, weak back-edges | `clust_weak`; `clust_weak_identity`; `clust_weak_backedge` |
| Library | Owned UTF-8 String, Vec growth/index/replacement, collection for loops, scalar output/assertions | `clust_string`; `clust_iteration`; native cleanup output |
| Cleanup | Scope-exit and replacement destruction, declaration-order complete cleanup, reverse actual initialization on failure | Native partial-construction and aggregate tests |
| Native tools | check/build/run/emit-rust, debug/release, artifacts, Clust.toml, C library linking | CLI integration suite |
| Historical Rust interop | Opt-in regression runner only; not an application language feature | Native adapter integration tests |

HIR and MIR reference interpreters are separate test oracles. Native tests also check independently expected values and destructor output. Passing an interpreter comparison alone is not sufficient evidence for generated unsafe Rust.

## Supported MVP Boundaries

The synchronous compiler implements each required MVP feature category above. It does not implement the entire foundation specification or every combination of these features. The following restrictions remain explicit:

- Generic inheritance forwards every class parameter in order to the base, including renamed type and const parameters. Specialized/reordered base arguments are rejected with E0412.
- Dynamic interfaces require concrete interface arguments and nongeneric instance methods. Generic implementers can forward their class parameters to the interface. More general parameter mappings and generic virtual methods are not implemented.
- Closures with scoped mutable captures support local direct calls. Passing or storing those closures, general FnOnce extraction, and broader capture-type inference remain unimplemented. Borrowing and owning escaping closures have narrower checked support.
- Weak access uses the documented `Weak<T>.with` callback API. General weak upgrade, borrowed-field targets and the old `weak` field modifier are not implemented.
- `for` uses read-only `len`/`at` collection iteration. Mutable iteration, general iterator traits and range syntax are not implemented. Vec compound indexed assignment requires an explicit read followed by `set`.
- The public foreign boundary is [C FFI](ffi.md). The old mixed profile and adapters are historical regression fixtures, not a supported application interface.

See [closure/weak semantics](semantics/closures-and-weak.md) and [runtime invariants](runtime-invariants.md). These restrictions describe conservative implementation boundaries; they do not prohibit later language extensions or silently relax ownership obligations. The earlier assessment is historical; its absence-of-code inventory is superseded by this document.

## Reproducible Checks

```sh
cargo test --workspace --offline
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --offline -- -D warnings
```

The minimum compiler version is Rust 1.88. Native tests require a local Rust compiler. `CLUST_RUSTC` selects it. The test suite includes debug and release execution; both use checked integer arithmetic by default. The recursive HIR oracle uses a larger test-thread stack for nested library calls. This is separate from native program stack requirements.

## Verified Snapshot — November 19, 2026

The complete workspace suite passed on aarch64 macOS with Rust 1.88: **273 tests passed, zero failures, one manual performance probe ignored by default**, including native debug/release execution, foreign Rust adapters, allocation accounting and failure-path cleanup.

```sh
RUSTUP_TOOLCHAIN=1.88 CARGO_INCREMENTAL=0 cargo +1.88 test --workspace --locked --offline --target-dir target/msrv
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --offline -- -D warnings
```

Formatting and Clippy passed without warnings on the installed default toolchain. All-target compilation was also checked with Rust 1.88. The suite includes 12 module-path checks and source/IR fixture regressions. All 13 storage checks pass, including native allocation accounting, growth, panic, double panic and simulated allocation failure. The generic inheritance and generic dynamic-interface examples were separately executed with the Rust 1.88 native backend in release mode. The closed-world class/interface conversion example returns 14 in both reference and native execution.

This is validation of the synchronous MVP and the boundaries above. It is not a claim of complete foundation-language coverage, a stable generated ABI, a formal soundness proof or performance parity with handwritten Rust.

## Async implementation update

The historical Tokio concurrency fixtures are isolated from the application compiler. The supported [native continuation runtime](native-continuations.md) propagates the `async` return effect without explicit await expressions. Explicit cleanup edges preserve resource destruction across suspension and cancellation. Native task APIs and bounded file reads/writes are available within the transition restrictions above; channels, actors, mutexes and full scheduler mobility remain outstanding. Kernel-dependent io_uring verification still requires a permitted Linux host.

## COLI compiler performance observation

On a local macOS arm64 debug compiler, `CLUST_COMPILER_TIMINGS=1 clust check examples/file_write/main.cl` exposed an ownership-initialization hot path: a fact lookup scanned every unrelated local in the function. Restricting the ordered sparse fact map to the queried local reduced one observed COLI pass from 5.03 s to 0.80 s and the timed check from roughly 18 s to 5 s. These are development observations rather than controlled benchmark distributions. The checker also installs FFI metadata before verification, avoiding a second redundant whole-program verification. Initialization and placement tests verify that disjoint field and owner facts, dynamic indices, moves and allocation counts are unchanged.

## Transition verification — December 1, 2026

The macOS workspace regression snapshot passed 318 tests with zero failures and one manual performance probe ignored. The loopback TCP test was excluded from that invocation because the local execution sandbox prevents binding a port; it passed in a separate permitted readiness run (five readiness cases passed). The snapshot covers C import/export, native async callables, owned task captures, cancellation, work stealing, bounded file requests, and storage placement. The CLI's subsequent feature isolation is checked in both default and legacy builds; its retired Rust import diagnostics, legacy mixed ownership and legacy scalar adapter tests passed separately. The VS Code server protocol integration also passed. Real Linux io_uring is not validated by these macOS results.

## TCP and task lifecycle update — December 2, 2026

Task completion now drains the entire child cancellation subtree; `join()` propagates a joined child failure through the parent's original unwind edge. Plain-data aggregate results include fixed arrays, tuples and scalar-only algebraic values. Ownership-bearing results with destruction obligations remain rejected until their discard contracts are implemented.

The bundled `core.net` IPv4 TCP API is verified with a native Clust client/server, partial transfers, cancellation and peer EOF after descendant cleanup. The readiness backend tests pass on macOS and Linux. Linux's ordinary container selected epoll after io_uring initialization was denied; the actual ring kernel cases remain a separate validation gate. See the [runtime verification record](native-continuations.md#task-scopes-and-tcp-verification--december-2-2026).

A complete macOS workspace snapshot with local networking permitted passed 327 tests, zero failures, and one ignored manual performance probe. The subsequent nonblocking admission correction passed all eight readiness cases on macOS and Linux, both generated Linux TCP cases, and the macOS TCP/descendant cleanup regressions. The final compiler and runtime also passed formatting, all-feature Clippy, and Rust 1.88 Linux-target checking. The task lifecycle probe is available under `performance/task-scope`.
