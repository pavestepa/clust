# Implementation Status

Normative sources, in order of precedence: [SPEC.md](../SPEC.md), the [language transition](language-transition.md); current plan and status: [native compiler checkpoints](native-compiler-checkpoints.md). This document refines them for its topic.

## Native compiler status

The [Clust implementation](../compiler/README.md) is the default. Cargo uses the Rust implementation for bootstrap. The language server and default continuation runtime use Rust. The [checkpoint record](native-compiler-checkpoints.md#native-default-28-december-2026) distinguishes the recorded self-build, the open C9 performance comparison and the [research backlog](native-compiler-checkpoints.md#research-backlog). Earlier test totals below describe their individual snapshots.

As of 2 January 2027, both compilers apply the [default COLI rules](native-compiler-checkpoints.md#default-coli-application-semantics). The [object example](../examples/application_semantics/main.cl) covers aliases, conditional setters, rebinding, snapshots and indexed mutation. The [linked tasks example](../examples/linked_tasks/main.cl) shows independent parent work, disjoint writes and per-child waits. The HIR and MIR reference interpreters exercise the synchronous example. The CLI exercises both examples with the native runtime interface.

Native debug and release builds use [A8.4](semantic-planning.md#lira-seal-and-arco) by default. LIRA runs before COLI. SEAL and ARCO use the verified program and [PURO](architecture.md#puro-planner-design) facts to select code. `CLUST_SEMANTIC=off` restores the previous PURO configuration. See [CLI controls](cli.md#puro) for explanations, analysis-only output and comparisons with planning disabled. The [Todo results](../performance/results/2026-12-16/puro-backend/live/README.md) separate compiler effects from runtime differences.

File and project builds can lower synchronous integer operations, direct calls, branches, fixed arrays and plain classes with supported scalar fields and trivial destruction to LLVM IR. Clang optimizes and links these programs. Manifest and standalone builds support LLVM objects and static archives. LLVM links scalar C imports with 32- or 64-bit integer and floating-point parameters using manifest library search paths. Synchronous C imports can also borrow [byte arrays](ffi.md#borrowed-byte-buffers) through the LLVM backend. Static libraries can export 32- and 64-bit integer functions through the C ABI using LLVM objects. LLVM represents a String as a static UTF-8 slice when reachable operations only construct it or read its length, emptiness or bytes. Bounds checks remain active. The native String descriptor borrows literal bytes until the first nonempty append. It then owns a contiguous UTF-8 buffer, reuses spare capacity, and releases it on clear, replacement or destruction. Vectors of plain and owning elements use a native pointer, length and capacity descriptor. Growth preserves the old allocation on failure, and element views follow the checked MIR borrowing contract. Unsupported programs report an error on the default path. The explicit `--by-rust-compile` path retains Rust emission. LLVM also runs destructors for supported scalar-field classes with multiple simultaneously live local resources, including moves, resource returns through factories, early returns, repeated loop iterations and propagation of a checked fault from a callee. Replacement destroys the previous value before committing the new value. Scope exit processes inner scopes first and destroys each scope’s live values in reverse initialization order. A destructor fault triggers cleanup of the remaining values. Interface result inference follows immutable local aliases, agreeing conditional arms and transparent self-recursive forwarding with a single candidate parameter. Functions can forward a verified borrowed class result through direct or indirect calls. Plain function values, synchronous indirect calls and enums with plain payloads lower to LLVM, including the bundled Option and Result examples. Nested plain tuples, fixed arrays and plain class payloads support projection in LLVM. Flat identity-observed classes support generation-checked weak handles, expiry before destructor execution and scoped read callbacks. Native regression examples include closures with scalar captures and runtime selection of generic interface implementations. Drop glue destroys nested owned fields, tuples, fixed arrays and enum payloads. A per-field liveness mask covers field replacement, field moves and constructor failure, and per-owner flags cover moved enum payloads and array elements. A second destructor fault aborts. Resource-owning closure environments and weak backedges through owning fields lower to LLVM. The [managed vector backend](native-compiler-checkpoints.md#checkpoint-2-status) supports element destructors, nested strings and vectors, replacement and unwinding. Some borrowed and nested computed projections remain unsupported. LLVM resume functions store a MIR block number and live storage in stable native frames. The prebuilt continuation runtime resumes those frames on yield and timer completion using the existing driver. Direct nested calls can return owned resources and propagate faults to the caller’s original cleanup edge. Indirect calls with known targets support plain results. The LLVM backend supports eligible suspended children, joins and cancellation. Some synchronous spawn signatures, file request aggregates and nested TCP continuations still need explicit [Rust fallback](cli.md#commands). The [live Todo benchmark](native-compiler-checkpoints.md#native-networking-and-postgresql-checkpoint-2026-12-16) uses a separate host for networking and PostgreSQL. [Design and experiment](language-transition.md#native-compiler-direction)

An empty `Vec<T>` has zero element capacity. Its first push reserves four slots unless the caller has reserved storage explicitly. Subsequent full-buffer growth transfers initialized elements to a larger allocation.

## Transition baseline

The native compiler supports [raw pointers](ffi.md#raw-pointers) with explicit `unsafe*` operations. The native compiler also supports [nullable C callbacks](ffi.md#c-callbacks), [owned slots](ffi.md#owned-storage) and [atomic words](ffi.md#atomic-words). The Rust reference parser still rejects application pointers and C callback types. Named functions and methods accept colon result types. [Scoped mutation example](../examples/unsafe/main.cl).

The colon result form supports explicit `: async T` and `: async` effects, propagated by MIR suspension analysis. Typed lambdas, explicit `var` capture access and higher-order callable effects are implemented for the verified native dispatch subset. Local owners can be promoted with `var owner;`; promotion is lexical and overlapping live exclusive loans are rejected by COLI. A later write may proceed between reads through other local names when those accesses are separate. A pending child retains access until its own wait completes.

The application CLI and editor reject direct Rust imports, mixed Rust modules, Cargo dependencies, and legacy await syntax. Bundled library source identity controls the bootstrap exception. Historical Rust and Tokio tests use the separate opt-in `legacy-interop-tests` runner; the default CLI build excludes the legacy importer, Rust parser and Tokio dependency graph. Trusted adapters can use the internal raw-pointer ABI and link libraries via manifest search paths. C exports support synchronous static-library builds. Synchronous foreign calls may run in native async programs, subject to raw-pointer liveness restrictions. See [FFI](ffi.md) for the remaining ABI boundaries.

The [runtime](../runtime/) supports a wider set of operations than the LLVM backend can emit today. See the [runtime and compiler choices for file and TCP examples](../examples/README.md#compiler-coverage).

Generated async programs select io_uring/epoll on Linux and kqueue/poll on macOS, with an explicit selection and diagnostic option. `core.fs` provides owned file handles with bounded offset reads and writes; `core.net` provides owned IPv4 TCP listeners and streams with cancellable accept, connect, receive and send. Native `spawn`, consuming `Task.join()` and cooperative `Task.cancel()` support plain-data results and eligible owned arguments. Task completion drains its descendant scopes before publishing the result. A work-stealing pool executes proven synchronous scalar-only tasks; resource and suspending frames remain owner-local. The frame placement analysis chooses stack slots, bounded frame arenas or heap storage for eligible classes. General lexical task groups, resource task results, phase mobility and additional placement classes remain pending.

The [native compiler checkpoints](native-compiler-checkpoints.md) define the remaining work. The target example corpus is tracked [separately from executable regression inputs](../examples/README.md); target-only APIs are not validated by passing the runnable corpus.

The workspace contains the `clust` CLI, `clust-native` bootstrap, `clust-runtime`, `clust-lsp` and the three Rust compiler crates `clust-frontend`, `clust-semantics` and `clust-core`. It builds independently from this checkout. The CLI accepts the syntax described in [Clust syntax](syntax.md).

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
- Weak access uses the `weak T` type qualifier and its `with` callback API (`Weak<T>.new` is deprecated). General weak upgrade and borrowed-field targets are not implemented.
- `for` uses read-only `len`/`at` collection iteration. Mutable iteration, general iterator traits and range syntax are not implemented. Vec compound indexed assignment requires an explicit read followed by `set`.
- Application source has no explicit views. The parser rejects `ref` patterns with E0109. A value-type `var` parameter is a mutable borrow of the caller's place, so the callee's writes update the caller, including through `(var T) => R` function values; immutable and temporary arguments, including temporary `var self` receivers, are rejected with E0317. A class `var` parameter mutates the object; assigning another object to it rebinds the parameter name. Two elements of one fixed-size array may be passed to one call (`swap(v[i], v[j])`) with a runtime check that the indices differ. A read-only parameter cannot be promoted in place or redeclared mutable under the same name.
- The public foreign boundary is [C FFI](ffi.md). The old mixed profile and adapters are historical regression fixtures, not a supported application interface.

See [closure/weak semantics](semantics/closures-and-weak.md) and [runtime invariants](runtime-invariants.md). These restrictions describe conservative implementation boundaries; they do not prohibit later language extensions or silently relax ownership obligations. The earlier assessment is historical; its absence-of-code inventory is superseded by this document.

## Reproducible Checks

```sh
cargo build --locked --offline -p clust-runtime
cargo test --locked --workspace --offline
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --offline -- -D warnings
```

Bootstrap requires Rust 1.88 or newer, Python 3.9 or newer, Clang and `ar`. Tests that exercise the generated Rust fallback use a local Rust compiler selected by `CLUST_RUSTC`. The test suite includes debug and release execution; both use checked integer arithmetic by default. The recursive HIR oracle uses a larger test-thread stack for nested library calls. This is separate from native program stack requirements.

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

On a macOS arm64 debug build of the Rust compiler, the equivalent of `CLUST_COMPILER_TIMINGS=1 clust --by-rust-compile check examples/file_write/main.cl` exposed an ownership-initialization hot path: a fact lookup scanned every unrelated local in the function. Restricting the ordered sparse fact map to the queried local reduced one observed COLI pass from 5.03 s to 0.80 s and the timed check from roughly 18 s to 5 s. These are development observations rather than controlled benchmark distributions. The checker also installs FFI metadata before verification, avoiding a second redundant whole-program verification. Initialization and placement tests verify that disjoint field and owner facts, dynamic indices, moves and allocation counts are unchanged.

## Transition verification — December 1, 2026

The macOS workspace regression snapshot passed 318 tests with zero failures and one manual performance probe ignored. The loopback TCP test was excluded from that invocation because the local execution sandbox prevents binding a port; it passed in a separate permitted readiness run (five readiness cases passed). The snapshot covers C import/export, native async callables, owned task captures, cancellation, work stealing, bounded file requests, and storage placement. The CLI's subsequent feature isolation is checked in both default and legacy builds; its retired Rust import diagnostics, legacy mixed ownership and legacy scalar adapter tests passed separately. The VS Code server protocol integration also passed. Real Linux io_uring is not validated by these macOS results.

## TCP and task lifecycle update — December 2, 2026

Task completion now drains the entire child cancellation subtree; `join()` propagates a joined child failure through the parent's original unwind edge. Plain-data aggregate results include fixed arrays, tuples and scalar-only algebraic values. Ownership-bearing results with destruction obligations remain rejected until their discard contracts are implemented.

The bundled `core.net` IPv4 TCP API is verified with a native Clust client/server, partial transfers, cancellation and peer EOF after descendant cleanup. The readiness backend tests pass on macOS and Linux. Linux's ordinary container selected epoll after io_uring initialization was denied; the actual ring kernel cases remain a separate validation gate. See the [runtime verification record](native-continuations.md#task-scopes-and-tcp-verification--december-2-2026).

A complete macOS workspace snapshot with local networking permitted passed 327 tests, zero failures, and one ignored manual performance probe. The subsequent nonblocking admission correction passed all eight readiness cases on macOS and Linux, both generated Linux TCP cases, and the macOS TCP/descendant cleanup regressions. The final compiler and runtime also passed formatting, all-feature Clippy, and Rust 1.88 Linux-target checking. The task lifecycle probe is available under `performance/task-scope`.
