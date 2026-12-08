# Native compiler migration checkpoints

**This is the single current delivery plan and status record.** SPEC.md and the [language transition](language-transition.md) define the target language; the earlier [native compiler plan](native-compiler-plan.md) and the phase tables in the language transition are historical.

Working-tree snapshot, 8 December 2026. The priority is application runtime performance with Clust's existing source-level convenience. The compiler and runtime are built with Rust. The migration target is a prebuilt toolchain that can compile every supported Clust application directly through LLVM without invoking Cargo or rustc during the application build.

## What happens when Clust builds a program today

The frontend resolves modules and types. COLI establishes ownership, borrow and return contracts. The compiler lowers the checked program to MIR, including success and unwind edges. The LLVM emitter verifies MIR and generates textual IR for the operations it understands. Clang optimizes and links that IR. File and manifest builds can also produce objects and static archives. Programs that exceed backend coverage still go through the application Rust emitter. This fallback is currently silent: it is not reported, it requires rustc and Cargo on the build machine, and the resulting program can have different performance. Consequently a successful ordinary build alone cannot establish LLVM coverage. Until checkpoint 7 removes the fallback, the CLI should report which backend built each program and provide an option that fails instead of falling back. [CLI selection](../cli/src/sync_command.rs) · [LLVM emitter](../compiler/core/src/llvm.rs)

| Area | Current implementation | Remaining boundary |
| --- | --- | --- |
| Interface dispatch | A plain interface parameter introduces an independent hidden type parameter. A forwarding summary can carry its identity through immutable aliases, agreeing conditional arms, call chains and single-candidate self recursion. | Constructor-to-field propagation, mutually recursive groups, heterogeneous collections, specialization budgets and separately compiled callers. |
| Ownership and cleanup | The backend records successful initialization order. Moves retire the source ownership record. Scope exit destroys live roots from inner scopes outward, newest first within a scope. If replacement fails while dropping the old value, the incoming value also needs cleanup. | Nested owned fields, arrays of resources, partial construction and destruction through projected places. |
| Strings and arrays | A native String starts with a descriptor over static UTF-8 bytes. A nonempty append materializes writable contiguous storage. Subsequent appends can reuse capacity. Fixed arrays lower to LLVM arrays. Plain-element Vec uses a data pointer, length and capacity, with checked element access. | A general COLI decision between borrowing and ownership, retained backing storage across suspension, and vectors whose elements have destructors. |
| Weak identity | An expected type such as `weak Node` creates the observer. For supported flat classes, an observed payload has a stable address. Lookup checks a generation, and destruction invalidates the observer before entering user code. | Inherited identity, backedges through owning fields, and weak captures across all supported task transitions. |
| Application pointers and FFI | Application parsing rejects raw pointer types, raw address formation and raw dereference. Bundled adapters can perform internal address operations. A foreign-call scope still exists for scalar C calls. LLVM supports scalar imports and a subset of C exports. | Typed foreign handles and bounded buffers with verified ownership and retention contracts. |
| Async and concurrency | LLVM emits a resume entry and a stable frame containing the MIR program counter, locals and cleanup state. The prebuilt runtime drives yield, timers and nested calls. Direct suspended calls can return an owner. A fault resumes the caller on its MIR unwind edge. | LLVM submission of I/O, spawn, join, cancellation, descendant draining and transfer to workers under the existing scheduler rules. |

Implementation entry points: [interface summaries](../compiler/core/src/check/interface_parameters.rs), [ordered cleanup](../compiler/core/src/llvm/cleanup.rs), [strings](../compiler/core/src/llvm/string.rs), [vectors](../compiler/core/src/llvm/vector.rs), [weak identity](../compiler/core/src/llvm/weak.rs), [frame lowering](../compiler/core/src/llvm/frame.rs) and [runtime ABI](../runtime/src/native_frame.rs).

## Remaining checkpoints and exit tests

| Checkpoint | Implementation work | Evidence required to close |
| --- | --- | --- |
| 1. Establish the comparison corpus | Record expected results, output, faults, destructor order and identity observations. Track which backend each case actually exercises. | Run MIR where its operations are supported. Compare both native backends and classify foreign or scheduler cases separately. Preserve the exact compiler revision and build profile. |
| 2. Complete aggregate cleanup | Lower MIR initialization and move state for individual fields, enum payloads and array elements. Handle replacement of a live field and failure partway through a constructor. Reuse the cleanup path for resource-owning closure environments. | Identical destructor traces on success, early return, partial move, failed replacement and unwind. A second destructor fault during unwind follows the runtime's double-fault rule. |
| 3. Complete weak and foreign boundaries | Preserve one identity through base-class views and moves. Invalidate it before user cleanup. Move remaining public pointer-only foreign operations behind typed adapters with explicit retention and release rules. | Check multiple observers, address reuse, parent/child backedges and expiration across suspension. Exercise C imports and exports from an independently built host and reject escaping buffer views. |
| 4. Finish long-range interface inference | Propagate concrete receiver information from a caller through factories, constructor arguments, fields and closures. Iterate summaries within recursive call groups. Memoize specializations and select a uniform representation where the concrete type stays unknown. | A factory used with two concrete writers yields two direct-call specializations. A runtime-selected writer still dispatches correctly. Inspect MIR or LLVM calls, measure code growth and test a separate caller against the exported ABI. |
| 5. Finish standalone COLI representation planning | Enumerate legal borrowed and owned representations using escape, identity, mutation, foreign retention and suspend liveness. Keep a conservative owned choice. Account for a small view retaining a large allocation. | Force each legal alternative on the same inputs and compare output and cleanup. Reject incompatible mutation while a view is live. Measure allocations and retained bytes across suspension and expose the chosen plan in diagnostics. |
| 6. Connect the remaining runtime operations | Extend the LLVM/runtime ABI for spawning, consuming a join handle, cancellation and I/O completion. Use existing owner-affinity and worker-transfer proofs. Preserve the failure edge and drain child scopes before publishing completion. | Run the existing task, worker and file-I/O suites with the application Rust tools unavailable. Verify cancellation while waiting, exactly-once resource release, propagation of worker faults and allocation reuse across repeated yields. Reserve socket checks for the final network gate. |
| 7. Retire Rust generation and run final acceptance | Once the corpus passes directly through LLVM, remove automatic Rust fallback and generated Cargo projects. Exercise the packaged compiler, runtime archive and Clang through normal CLI entry points. Run the network comparison last. | Build and run files and manifests, link a C host, and run the full suite with a recorded final revision. Then compare equivalent HTTP → JSON → PostgreSQL → JSON services against Rust at equal concurrency, queries and inputs. Record throughput, p99, allocations, retained memory, binary size and clean/incremental build times. |

## Tracked language-surface changes

These source-level changes follow accepted decisions. They are independent of the backend checkpoints and can land at any point before checkpoint 7.

| Item | Implementation work | Evidence required to close |
| --- | --- | --- |
| Remove views from application source | Done. The application grammar rejects `ref` and `ref var` patterns and prefix `*` dereference with `E0109`, so a view can no longer be declared or rebound. Internal views for COLI, base-class views and closure captures remain. The `views`, `borrowed_classes`, `borrowed_results`, `borrowed_storage`, `borrowed_storage_write`, `enum_refinement` and `storage_modes` examples and their targets use plain bindings and keep their exit codes. A value-type `var x: T` parameter is a mutable borrow of the caller's place; immutable and temporary arguments are rejected with `E0317`. | Done: the CLI and language server reject each removed form; a value-type `var` parameter updates the caller in the LLVM backend, the Rust fallback, the HIR and MIR interpreters, and through `(var T) => R` function values. |
| Add `core.cell` with `Cell<T>` | Define `pub class Cell<T> { pub val: T; new(val: T) { self.val = val; } }` as described in the [Cell<T> decision](decisions/value-and-class-semantics.md#cellt). In the checker, exempt `val` of a `Cell<T>` from exclusive access within one task, while still requiring a `var` path to the writer's reference. For a class-type `T`, lower a write as a replacement with exactly-once destruction and reject a borrow of `val` used after a write through another alias. Reject sharing a cell between tasks for writing. | Two holders of one `Cell<i32>` both write `val` while both stay live, and the final value reflects every write in program order. A value read from `val` before a write keeps its copy. A `Cell<Animal>` written through a second alias destroys the old object exactly once, with identical destructor traces in both native backends. A borrow of a class-typed `val` used after such a write is rejected. A cell captured by two tasks for writing is rejected. The same pattern on an ordinary class, and a write without a `var` path, are still rejected. A local cell that does not escape compiles without a heap allocation. |

## Build-time and code-size budget

Compile time is a product requirement, not only a measurement. Every checkpoint that adds analysis (interface summaries, specialization, representation planning) must record `CLUST_COMPILER_TIMINGS` for the example corpus before and after the change and must not regress it without an explicit note. Specialization must have a budget: a bounded number of instances per generic function, after which the compiler uses the uniform representation and reports it in diagnostics. The final gate compares clean and incremental build times with equivalent Rust projects. Learned plan selection is evaluated only after the deterministic rule-based planner meets these budgets.

Tracked open item, **large array literals compile slowly**: the [`var` rebinding research](research/var-rebinding.md#compile-time) found that a 1,024-element array literal takes about 2.5 s in contract pass 3 and two such literals take about 10 s, so the cost grows faster than linearly with literal size. To close it, profile pass 3 on `performance/var-rebinding/array_sum_readonly.cl` and remove the per-element work that does not scale. Evidence: `CLUST_COMPILER_TIMINGS` reports pass 3 for a 1,024-element literal in milliseconds, and doubling the literal size at most doubles that time.

## Toolchain dependency

The backend emits textual LLVM IR and invokes an external Clang (`CLUST_CLANG`) to optimize and link. This is the accepted dependency for the first release. Linking LLVM as a library, to remove the separate Clang requirement and the textual IR round trip, is a later goal and is not part of these checkpoints.

## Verification already performed

A native async regression built an application with both application Rust tools unavailable. Its child yielded, returned an owned object, and the caller replaced its previous object. Output was `AB` and exit status was `7`, checking both destructor calls. The non-TCP CLI suite also passed 60 tests at an earlier checkpoint. Later frame changes received focused regression tests. A full run of the final revision and the network gate remain open. [Async regression tests](../cli/tests/commands/native_continuations.rs) · [LLVM CLI regression tests](../cli/tests/commands/published_examples_and_benchmarks.rs)

| Workload on arm64 macOS | Clust median | Rust median | Output check |
| --- | ---: | ---: | --- |
| Collatz, five timed pairs after warmup | 215.9 ms | 215.4 ms | Both returned 54 |
| Vec growth and capacity reuse, nine timed pairs after warmup | 10.43 ms | 14.14 ms | Both printed 332701564844113920 |

These are process elapsed times for two workloads. The application-level comparison is still open. [Benchmark sources, flags and ranges](../performance/bench/README.md)

To reproduce the owned-return check from the repository root, first build the compiler and its matching runtime archive, then run the CLI regression:

```sh
cargo build --locked -p clust -p clust-runtime
cargo test --locked -p clust --test commands llvm_continuations_return_resources_without_application_rust
```

The test harness uses Cargo to run the test itself and disables Cargo and rustc for the child application build. For the original seven-stage design and broader language status, see the [migration plan](native-compiler-plan.md) and [implementation status](implementation-status.md).
