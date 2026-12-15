# Native compiler migration checkpoints

**This is the single current delivery plan and status record.** SPEC.md and the [language transition](language-transition.md) define the target language; the earlier [native compiler plan](native-compiler-plan.md) and the phase tables in the language transition are historical.

## PURO research and implementation

**Direction adopted 16 December 2026. The [verified MIR boundary and baseline PURO plan](architecture.md#current-implementation) are implemented. P0–P5 have experimental subsets below. The full gates remain open.** The compiler and runtime are built with Rust. The production target remains direct LLVM compilation with a prebuilt toolchain. The [native migration](#remaining-checkpoints-and-exit-tests) supplies the backend coverage and safety contracts required by PURO. The measured optimizations below predate this planner.

**Research question.** Can Clust use consumer demand to eliminate intermediate data and work, preserve every observable obligation and approach hand-optimized Rust on both execution time and memory use within a +50% compilation ceiling?

The primary workload is the [Todo HTTP backend](../performance/todo/README.md). Compare identical Clust source with PURO disabled and enabled, Tokio/Axum/Hyper with Serde, and a handwritten AArch64 control for canonical request bytes. Keep replay, single-request latency and live TCP results separate. The offline Rust control omits Axum and Hyper. The PostgreSQL experiment remains the final migration gate.

- **P0, partial.** The harness validates every response against a state model, measures build and replay time, peak RSS and vector allocation requests, and saves raw samples and optimized IR. See the [first results](../performance/results/2026-12-16/todo/README.md). Axum, TCP and Rust build ratios still require verification.
- **P1, partial.** Local demand propagates through copies, projection masks and cyclic dependencies. Obligations retain block IDs and successor order. A whole-program worklist propagates demand through direct arguments and closed scalar tuple results, including mutual recursion. Unknown calls, return contracts beyond this subset and precise lifetime costs remain open.
- **P2, experimental.** A bounded symbolic check validates a wrapping sum over fixed unsigned arrays. The [microtest](../performance/bench/puro/reduce.cl) isolates this rewrite. The application uses checked arithmetic and a separate byte predicate inlining experiment. No default rollout or general heap elimination claim follows from either test.

- **P3, first byte plans.** Both Clust builds use call-scoped C buffers and the same application. PURO selects guarded bulk operations for `core.bytes`. See the [paired ARM64 measurements](../performance/results/2026-12-16/todo-bytes/README.md). The API-level rewrite to buffer I/O was manual. Automatic discovery of ordinary byte loops, retained views across suspension and end-to-end TCP remain open.

- **P3, tuple layouts.** Narrow connected groups of homogeneous scalar tuples across direct calls and returns. Recheck MIR and suspension facts. Keep full storage for mutable projections, views, indirect signatures and escaping values.
- **P4, bounded search.** The byte inlining budget now uses deterministic dynamic programming with tests against exhaustive enumeration. The estimate counts exposed call sites. Profile-based ranking, cache invalidation and general graph search remain open.
- **P5, async and service validation.** Small direct leaf activations can borrow a single parent slot. Tests cover reuse, faults, cleanup, cancellation, recursion and spawn. The [paired measurements](../performance/results/2026-12-16/puro-frames/README.md) include an allocation probe. The service benchmark and its current limits are recorded below.

### Native networking and PostgreSQL checkpoint, 2026-12-16

The [concurrent benchmark](../performance/todo/README.md#concurrent-postgresql-benchmark) uses pooled nonblocking libpq and language-specific JSON codecs. The earlier [sequential run](../performance/results/postgres/20261215T173523.219840Z/analysis.md) used SQL-generated JSON. The [native server](../performance/todo/README.md#native-clust-networking) uses the Clust continuation scheduler, kqueue, reusable TCP buffers and Clust HTTP handlers with PURO byte scans. Socket-pair tests cover 1,024 clients and delayed dispatch.

| Apple Silicon experiment | Verified samples | Finding |
| --- | ---: | --- |
| [Tokio and Hyper host](../performance/results/postgres-async/20261215T175318.319994Z/analysis.md) | 125 | Hosted PURO reached 112,610 requests/s at 1,024 clients with 16 PostgreSQL sessions. |
| [Seven variants including native Clust](../performance/results/postgres-async/20261215T182034.994173Z/analysis.md) | 245 | At 1,024 clients native PURO reached 113,405 requests/s and 16.06 MiB peak server RSS. Its median p99 was 15.82 ms versus 11.56 ms for native COLI. |
| [Paired native builds](../performance/results/postgres-async/20261215T184204.973054Z/analysis.md) | 160 | Native PURO throughput rose 31.3% at one client and 4.9% at 1,024. At 1,024 median p99 rose from 11.46 to 12.25 ms. Each build had lower p99 in four rounds. |
| [Instrumented native builds](../performance/results/postgres-async-profile/20261215T190119.262128Z/analysis.md) | 80 | Across 2,293,760 measured requests the profile matched each client timing to its server stages. At 1,024 clients the slowest 1% of PURO requests averaged 12.58 ms, including 12.23 ms waiting for a session and 6.63 µs from observed PostgreSQL readiness to callback entry. |

The [scheduler probe](../performance/results/2026-12-16/kqueue/README.md) covers batched one-shot kqueue registrations and bounded probe deferral. At one active Unix socket pair, 16,384 ready cycles used 16,385 kevent calls, down from 98,305. Use the paired native builds for throughput comparisons and the [latency profile](../performance/todo/README.md#native-latency-profile) for request attribution.

**PostgreSQL tuning is paused.** Keep the benchmark default at 16 sessions. The pool was nearly fully occupied at 1,024 clients. The readiness interval includes database execution, transport and delays before polling. The profile alone cannot establish whether a larger pool would improve throughput. When resuming, rotate 8, 16 and 32 sessions at fixed load, separate SQL execution from polling delay, then evaluate direct session handoff and pipelining. Linux readiness validation remains open.

### Further PURO work

Next evaluate dynamic buffer retention. Repeat the same trace with helper extraction and a second consumer. Reject any optimization that changes the response stream, fault order or cleanup.

### Research experiments

| Hypothesis | Controlled comparison | Evidence against the hypothesis |
| --- | --- | --- |
| Demand analysis removes work beyond LLVM alone | Same producer and reduction with PURO disabled and enabled. Vary length, reuse and helper extraction. Inspect optimized IR and allocation traces. | LLVM already removes the intermediate, or planning adds cost without a measurable gain. |
| Choosing when to copy can lower peak memory | Vary backing buffer size, retained field size, concurrent requests and delay before release. Force each legal plan. | Selection retains more bytes or increases latency compared with the simpler rule. |
| Regional planning improves on local rules | Compare greedy selection, bounded search and exhaustive enumeration on small graphs with shared producers. | Search rarely improves on greedy choices or repeatedly misses the best measured legal plan. |
| Benefits survive growth and refactoring | Compare inline and helper-based variants, then generated projects of 10k and 100k lines with a single edited function. | Summary invalidation touches unrelated regions, gains disappear or either build limit fails. |

### Implementation sequence

| Stage | Work and dependencies | Exit evidence |
| --- | --- | --- |
| P0. Baselines | Extend [the benchmark harness](../performance/bench/README.md) and native checkpoint 1. Pin an ordinary Clust revision, equivalent Rust programs and expected outputs. Count allocations, allocated bytes, peak live bytes and compiler peak RSS separately. | Reproducible raw samples, backend identity, optimized IR and timings for the reduction, retained sequence and helper variants. Exclude silent Rust fallback from native results. |
| P1. Analysis only | Add [demand and obligation summaries](architecture.md#puro-planner-design) to verified MIR. Start with scalar and plain collection uses. Emit explanations without changing lowering. | Snapshot projections, branches, multiple consumers, recursion and opaque calls. Verify unchanged executable behavior and measure analysis overhead. |
| P2. First verified rewrite | Implement one producer-to-wrapping-reduction rewrite, a conservative plan and a verifier. Allow tests to force legal plans. | Remove an actual intermediate allocation. Compare outputs and fault traces on empty, single, large and invalid inputs. Reject deliberately invalid plans, reordered checks and lost effects. |
| P3. Representation choices | Extend native checkpoint 5 to strings, arrays, scalar fields and deferred materialization. Require checkpoints 2 and 3 for affected cleanup, identity and foreign cases. | Compare forced alternatives and delayed retention. Verify cleanup on unwind, weak identity and mutation barriers. Keep unsupported regions on ordinary lowering. |
| P4. Bounded search | Implement tree planning, graph partitioning, function summaries and deterministic limits. Reuse checkpoint 4 specialization information. | Report time and memory gaps to exhaustive small cases, cache invalidation, code growth, reproducibility and both build ratios at scale. |
| P5. Application validation | After native checkpoint 6, test suspension, cancellation and ownership transfer. Run the [HTTP and database experiment](language-transition.md#application-performance-experiment) with checkpoint 7. | Publish throughput, p99, allocations, retained bytes, peak RSS, binary size and clean/edit timings before and after helper extraction. Require matching results, faults and cleanup. |
| P6. Optional learned ranking | Only after deterministic planning meets the budget, train a small offline model on measured legal alternatives. Split training and evaluation by project. | Keep only if held-out workloads improve over deterministic selection within the same ceiling. Pin weights and include inference cost. Retain deterministic fallback. |

**Decision rule.** Reject any semantic mismatch. For each workload declare the primary metric before measuring, report dispersion and all regressions, and prefer the simpler plan when the change is within noise. Keep time and peak memory visible separately. If one improves at the expense of the other, document the trade-off before enabling it by default. A failed experiment narrows eligibility or removes the rule. No stage assumes a globally optimal implementation.

## Deep optimization checkpoints (15 December 2026)

| Step | Status and acceptance criteria |
| --- | --- |
| 0. LLVM worker phases | Implemented for eligible direct loop calls from resumable functions. Verify repeated calls, local copies, copy-out, original fault location and owner cleanup. |
| 1. Panic effects | Implemented for direct scalar calls, including recursive groups. Reject unknown operations, indirect calls, foreign calls, resource cleanup and potential traps. Keep checked arithmetic guards. |
| 2. Loop reductions and unrolling | Implemented bounded period-based unrolling for wrapping fixed-array sums. The hint uses modulus / gcd(modulus, stride). Independent accumulators for nonperiodic reductions remain open. |
| 3. SIMD and constant arithmetic | Implemented AArch64 SIMD hints and wrapping 64-bit scaled addition for selected Array and Vec loops. Checked arithmetic keeps its original path. Broader target cost models and other loop forms remain open. |
| 4. Aliasing and invariant motion | Implemented for plain read-only array kernels with a unique COLI origin per access. Hoist descriptors while retaining per-input bounds checks. Mutable, escaping and ambiguous origins keep the original path. ARM64 dot products request independent accumulators. |
| 5. Compilation cost | Implemented dependency-based return inference and reuse of the checker’s verified MIR in the CLI. The checker shares generic syntax and reuses COLI validation for the same immutable MIR. Simple owned returns bypass provenance propagation. Transformed backend MIR still undergoes verification. See the linked report for end-to-end build timings. Separate linker and LLVM pass profiling remains open. |

See [measured loop and panic results](../performance/results/2026-12-15/deep-optimizations/README.md) for baseline, paired samples and limitations.

LLVM resume status 7 transfers a separately allocated packet through the worker pool. Only copied numeric arguments and plain results cross the boundary. The owner retains the frame and commits the result after success. The packet allocator symbol requires a matching prebuilt runtime. Rebuild both profiles with `cargo build -p clust -p clust-runtime` and the same command with `--release`. A cost threshold for short loops remains open.

On macOS ARM64, fib(40) took 340.05 ms on 546f8dd, 254.26 ms after scalar panic analysis and 263.84 ms with Rust. These are medians of 12 timed processes after one warm-up, rotating the first binary each round. Clust used release mode and Rust used opt-level 3, both with overflow checks off. Each process returned 200. This is a local comparison of one workload.

## What happens when Clust builds a program today

The frontend resolves modules and types. COLI establishes ownership, borrow and return contracts. The compiler lowers the checked program to MIR, including success and unwind edges. The LLVM emitter verifies MIR and generates textual IR for the operations it understands. Clang optimizes and links that IR. File and manifest builds can also produce objects and static archives. Programs that exceed backend coverage still go through the application Rust emitter. This fallback is currently silent: it is not reported, it requires rustc and Cargo on the build machine, and the resulting program can have different performance. Consequently a successful ordinary build alone cannot establish LLVM coverage. Until checkpoint 7 removes the fallback, the CLI should report which backend built each program and provide an option that fails instead of falling back. [CLI selection](../cli/src/sync_command.rs) · [LLVM emitter](../compiler/core/src/llvm.rs)

| Area | Current implementation | Remaining boundary |
| --- | --- | --- |
| Interface dispatch | A plain interface parameter introduces an independent hidden type parameter. A forwarding summary can carry its identity through immutable aliases, agreeing conditional arms, call chains and single-candidate self recursion. | Constructor-to-field propagation, mutually recursive groups, heterogeneous collections, specialization budgets and separately compiled callers. |
| Ownership and cleanup | The backend records successful initialization order. Moves retire the source ownership record. Scope exit destroys live roots from inner scopes outward, newest first within a scope. If replacement fails while dropping the old value, the incoming value also needs cleanup. Generated drop glue destroys nested fields, tuples, fixed arrays and enum payloads; a class with resource fields keeps a liveness bit per field, which drives field replacement, field moves and constructor failure; moved-out enum payloads and fixed-array elements have per-owner drop flags. | Replacing resource elements through borrowed aggregates or nested computed projections, nested computed moves, and `Vec` elements with destructors. |
| Strings and arrays | A native String starts with a descriptor over static UTF-8 bytes. A nonempty append materializes writable contiguous storage. Subsequent appends can reuse capacity. Fixed arrays lower to LLVM arrays. Plain-element Vec uses a data pointer, length and capacity, with checked element access. | A general COLI decision between borrowing and ownership, retained backing storage across suspension, and vectors whose elements have destructors. |
| Weak identity | An expected type such as `weak Node` creates the observer. For supported flat classes, an observed payload has a stable address. Lookup checks a generation, and destruction invalidates the observer before entering user code. | Inherited identity, backedges through owning fields, and weak captures across all supported task transitions. |
| Application pointers and FFI | Application parsing rejects raw pointer types, raw address formation and raw dereference. Bundled adapters can perform internal address operations. LLVM supports scalar imports, call-scoped C byte buffers and a subset of C exports. | Typed foreign handles, asynchronous buffers and explicit retention contracts beyond a synchronous loan. |
| Async and concurrency | LLVM emits a resume entry and a stable frame containing the MIR program counter, locals and cleanup state. The prebuilt runtime drives yield, timers and nested calls. Direct suspended calls can return an owner. A fault resumes the caller on its MIR unwind edge. | LLVM submission of I/O, spawn, join, cancellation, descendant draining and worker transfer beyond direct scalar loop calls. |

Implementation entry points: [interface summaries](../compiler/core/src/check/interface_parameters.rs), [ordered cleanup](../compiler/core/src/llvm/cleanup.rs), [strings](../compiler/core/src/llvm/string.rs), [vectors](../compiler/core/src/llvm/vector.rs), [weak identity](../compiler/core/src/llvm/weak.rs), [frame lowering](../compiler/core/src/llvm/frame.rs) and [runtime ABI](../runtime/src/native_frame.rs).

## Remaining checkpoints and exit tests

| Checkpoint | Implementation work | Evidence required to close |
| --- | --- | --- |
| 1. Establish the comparison corpus | Record expected results, output, faults, destructor order and identity observations. Track which backend each case actually exercises. | Run MIR where its operations are supported. Compare both native backends and classify foreign or scheduler cases separately. Preserve the exact compiler revision and build profile. |
| 2. Complete aggregate cleanup | Mostly done; see [checkpoint 2 status](#checkpoint-2-status). Lower MIR initialization and move state for individual fields, enum payloads and array elements. Handle replacement of a live field and failure partway through a constructor. Reuse the cleanup path for resource-owning closure environments. Remaining: replacement through borrowed aggregates and nested computed projections, nested computed moves, and `Vec` elements with destructors. | Done for fields, fixed arrays and enum payloads: identical destructor traces on success, early return, partial move, failed replacement and unwind, and a second destructor fault aborts, in [destructor_traces.rs](../cli/tests/commands/destructor_traces.rs). |
| 3. Complete weak and foreign boundaries | Preserve one identity through base-class views and moves. Invalidate it before user cleanup. Move remaining public pointer-only foreign operations behind typed adapters with explicit retention and release rules. | Check multiple observers, address reuse, parent/child backedges and expiration across suspension. Exercise C imports and exports from an independently built host and reject escaping buffer views. |
| 4. Finish long-range interface inference | Propagate concrete receiver information from a caller through factories, constructor arguments, fields and closures. Iterate summaries within recursive call groups. Memoize specializations and select a uniform representation where the concrete type stays unknown. | A factory used with two concrete writers yields two direct-call specializations. A runtime-selected writer still dispatches correctly. Inspect MIR or LLVM calls, measure code growth and test a separate caller against the exported ABI. |
| 5. Finish standalone COLI representation planning | Enumerate legal borrowed and owned representations using escape, identity, mutation, foreign retention and suspend liveness. Keep a conservative owned choice. Account for a small view retaining a large allocation. | Force each legal alternative on the same inputs and compare output and cleanup. Reject incompatible mutation while a view is live. Measure allocations and retained bytes across suspension and expose the chosen plan in diagnostics. |
| 6. Connect the remaining runtime operations | Extend the LLVM/runtime ABI for spawning, consuming a join handle, cancellation and I/O completion. Use existing owner-affinity and worker-transfer proofs. Preserve the failure edge and drain child scopes before publishing completion. | Run the existing task, worker and file-I/O suites with the application Rust tools unavailable. Verify cancellation while waiting, exactly-once resource release, propagation of worker faults and allocation reuse across repeated yields. Reserve socket checks for the final network gate. |
| 7. Retire Rust generation and run final acceptance | Once the corpus passes directly through LLVM, remove automatic Rust fallback and generated Cargo projects. Exercise the packaged compiler, runtime archive and Clang through normal CLI entry points. Run the network comparison last. | Build and run files and manifests, link a C host, and run the full suite with a recorded final revision. Then compare equivalent HTTP → JSON → PostgreSQL → JSON services against Rust at equal concurrency, queries and inputs. Record throughput, p99, allocations, retained memory, binary size and clean/incremental build times. |

### Checkpoint 2 status

Drop glue ([glue.rs](../compiler/core/src/llvm/glue.rs)) is one internal function per droppable type: the type's own destructor first, then fields in declaration order, array elements in index order and the active enum payload. Glue functions share the caller's fault flag: a failing part sets it and cleanup goes on; a second failure, or any failure when the caller is already unwinding, calls `abort`. This is the interpreters' rule (the first panic is kept, a second is `DoublePanic`).

A class whose fields own resources has an `i64` liveness mask after its fields (inside the heap payload for a weak target). A store into such a field drops the live old value first; if that fails, the new value is stored, dropped and the frame unwinds with the field vacant. Moving a field out clears its bit. In a constructor each field write also takes a stamp from the frame's initialization clock; when the constructor unwinds, the live fields are dropped newest first, and the user `drop` never runs. Moving a part out of an enum payload, tuple or constant array element sets a per-owner flag byte, stored in the native frame for resumable functions; the owner's glue then walks the value and skips moved parts.

Results with the application Rust tools unavailable:

- Now lower through LLVM: `borrowed_storage`, `clust_captures` and `clust_weak_backedge`. Their output and exit status match the Rust fallback.
- `file_read` and `file_write` get past cleanup and stop at `unsupported native aggregate element`: `read_at` returns a tuple with a raw byte pointer. That is a checkpoint 3 typed-buffer item, and then checkpoint 6 I/O.
- `owned_buffer`, `clust_animals`, `clust_continuations_resources`, `clust_dynamic`, `clust_generic_inheritance` and `clust_iteration` stop at `native Vec requires plain elements`.
- `clust_weak_identity` stops at `aggregate requires managed class storage` (inherited identity, checkpoint 3).
- `clust_async` and `tcp_echo` stop at task handles (checkpoint 6).

Element replacement and remaining limits:

- Direct constant- or computed-index replacement in a locally owned fixed array of up to 64 elements now uses the same per-owner flags as partial moves. The old element is marked vacant before destruction and the flag is cleared after successful assignment. If destruction fails, the incoming value is destroyed and owner cleanup skips the vacant slot. Arrays with a computed write or move use one flag byte per element in index order; constant-only writes retain sparse flags. Bounds failure occurs before evaluating the incoming value. Direct fields of locally owned tuples use sparse flags keyed by field position, including when scalar and resource fields are mixed. Nested tuple fields and constant array indices share this path-based tracking. Repeated writes to a leaf reuse its flag; sibling leaves have independent flags. Borrowed owners, nested computed indices and overlapping parent/child replacement paths remain outside this extension.
- Moving a whole element from a locally owned fixed array of up to 64 elements marks the selected slot vacant after the bounds check. Returning that owner transfers cleanup to the caller. An out-of-bounds move leaves every slot live. Nested computed projections and moves through borrowed arrays remain unsupported.

The benchmarks in `performance/bench` produce identical LLVM IR and binary sizes before and after. Examples that already lowered are unchanged too.

### Checkpoint 6 implementation plan

Assessed after the A–F optimization series; not started. Today `emit-llvm` stops at task handles for `examples/clust_async` and `tcp_echo`. After checkpoint 2, `file_read` and `file_write` stop at the raw byte pointer returned by `read_at`, and `owned_buffer` stops at a `Vec` whose elements have destructors. The native frame protocol in [native_frame.rs](../runtime/src/native_frame.rs) has four resume results (complete, yield, sleep, child call); the Rust fallback uses the closure-based `Task<R>` and `CancelToken` in [continuation.rs](../runtime/src/continuation.rs). Each slice below lands with its tests passing and the fallback still available:

1. **Task handle.** Lower `Task<T>` to a pointer to a runtime task cell holding the state (pending, complete, consumed), the result bytes, the waiting frame and the child `CancelToken`. Dropping an unjoined handle cancels a pending task, as `Task::drop` does.
2. **Spawn.** A new resume result asks the runtime to allocate the child frame, start it as its own phase under `parent_token.child()` through `Step::Fork`, and return the handle to the parent. Child completion writes the result into the cell and reports through `finish` and `child_finished`, so a parent scope drains its children before it completes.
3. **Join.** A resume result that names a handle: a completed task copies its result and the parent continues; otherwise the cell records the parent frame and the runtime makes it ready on completion. A child fault resumes the parent on its MIR unwind edge.
4. **Cancel.** Cancel the token, then join. Each suspension point checks the token before resuming and enters the unwind edge with a cancellation fault, matching the fallback's order of cleanup.
5. **Workers.** Frames of functions that `movable_tasks` proves movable are submitted through the existing offload path; others stay owner-local. `var` parameters already use copy-in/copy-out on direct calls; a suspended callee that still holds a pointer slot into the caller frame relies on heap frames not moving, which needs a test with a worker phase.
6. **I/O submission.** Map `file_read_block`, `file_write_block` and the socket operations to `IoDriver` submissions that complete into the frame's buffer slot. This needs checkpoint 2 cleanup for the resource examples.

Each slice runs the task, worker and file-I/O suites with the application Rust tools unavailable (`CLUST_RUSTC` and `CLUST_CARGO` pointing to missing files), then compares output and destructor order with the fallback.

## Tracked language-surface changes

15 December 2026. The static baseline accepts struct, fn methods, square literals, separate Clone and Copy derivations, and divergent results (`!` and `async !`). Read-only parameters reject promotion. Generic constraints remain distinct through forwarding.

| Feature | Implemented | Boundary |
| --- | --- | --- |
| Shared state | Local scalar slots, atomic word updates, mutex-protected nested records, snapshot reads and conditional commits | Integer and boolean literals, matching ordered record fields and immutable handle parameters. No arbitrary object graphs or escaping callbacks. |
| Arrays | Typed growable literals in bindings, explicit returns and direct calls to same-module non-generic functions. Growth through local aliases selects vector storage. Fixed arrays and `Array<T>` copy Copy-only elements independently, including through a generic bound. | Literals without a vector requirement retain fixed storage. Inference is lexical and may require an explicit element type. Native growable elements requiring per-element cleanup remain unsupported. |
| Immutable string | Byte equality, copy, length, indexing, prefix and suffix checks, UTF-8 checked slices and concatenation. Literal joins fold before MIR. LLVM slices reuse the input bytes. | Dynamic joins retain their backing bytes until executable shutdown. The growable `String` builder remains separate. |

The frontend treats a bare handle use as possible publication. A shared operation loads a snapshot, runs its restricted body without holding a lock and conditionally replaces the entire state. Failed arithmetic cannot publish a draft. Native task frames support spawn, join and cancellation. Published handles share reference-counted storage. Scalar updates use atomic compare-exchange. A record uses one mutex across all field paths. Direct scalar helpers in callbacks must pass a transitive check that excludes cycles, loops and external effects.

See the [behavior tests](../compiler/core/tests/behavior_revision.rs) and [task tests](../cli/tests/commands/native_continuations.rs). Remaining work includes erased capability dispatch, named shared payloads and broader effect inference. Keep superoptimization outside this baseline.

Pending [declaration revision](semantics/declarations.md). Update parsing, checking, formatting, LSP, examples and native conformance tests together. Preserve extend and enum syntax.

These source-level changes follow accepted decisions. They are independent of the backend checkpoints and can land at any point before checkpoint 7.

| Item | Implementation work | Evidence required to close |
| --- | --- | --- |
| Remove views from application source | Done. The application grammar rejects `ref` and `ref var` patterns and prefix `*` dereference with `E0109`, so a view can no longer be declared or rebound. Internal views for COLI, base-class views and closure captures remain. The `views`, `borrowed_classes`, `borrowed_results`, `borrowed_storage`, `borrowed_storage_write`, `enum_refinement` and `storage_modes` examples and their targets use plain bindings and keep their exit codes. A value-type `var x: T` parameter is a mutable borrow of the caller's place; immutable and temporary arguments are rejected with `E0317`. | Done: the CLI and language server reject each removed form; a value-type `var` parameter updates the caller in the LLVM backend, the Rust fallback, the HIR and MIR interpreters, and through `(var T) => R` function values. |
| Disjoint array elements in one call | Done. `f(v[i], v[j])` on a fixed-size array is accepted when the places differ only by indices; `mir::disjoint` inserts an `assert_disjoint` check that panics with the source of both arguments, omitted for distinct constants and `i`/`i + k`. Supported by the LLVM backend, the Rust fallback and both interpreters. | Done: `var_parameters` and CLI tests cover acceptance, the trap in every backend and static rejection of `v[i], v[i]`; in a 20M-call loop the check is within measurement noise (290 ms with it, 310 ms with it removed by hand, 280 ms with a manual copy of the read argument; Rust `split_at_mut` 220 ms). |
| Array assignment | Preserve aliases for all Array element types. Require Copy elements for explicit copying. Reject Clone-only elements. | Verify alias visibility, independent copies and rejection of noncloneable elements. |

## Build-time and code-size budget

**Initial ceiling: +50% end to end.** Evaluate each workload and build mode independently. Let `P` be median wall time with PURO, `C` ordinary Clust with planning disabled on the same revision, and `R` equivalent ordinary Rust. Require `P / C <= 1.50` and, where a matched Rust build exists, `P / R <= 1.50`. With both references the limit is `1.50 × min(C, R)`. For example, 800 ms in Clust and 1,000 ms in Rust allow 1,200 ms. Report missing comparisons explicitly. A Clust-only pass leaves Rust parity unverified.

- Measure clean release builds from empty project outputs and incremental release rebuilds after the same small behavior-changing edit. Restore the same warmed project state before each edit. Include the full command through linking, even if a tool rebuilds everything. Exclude toolchain installation, compiler construction and dependency downloads.
- Pin hardware, toolchains, dependency versions, target CPU, parallelism, optimization and safety settings. Use prebuilt matching runtimes. Rotate build order after a warm-up and collect at least nine timed runs per case. Publish raw times, medians, spread, commands and revisions. Keep the P0 reference to expose regressions shared by both Clust modes.
- Use `CLUST_COMPILER_TIMINGS` for diagnosis. Separate analysis, planning, verification, LLVM and linking where available. Include downstream costs in the ceiling. A faster clean build cannot offset a failed edit build.
- Cap specialization count per generic function and use a uniform representation on exhaustion. Record fallback counts and binary size. If either ratio exceeds the ceiling, reduce search, reuse summaries or disable the costly rule and remeasure before rollout. After passing, reduce overhead toward 1.00× without losing verified gains.

Fault sites (done): every panic site calls one cold `@clust.fault(ptr site)` handler with a constant `{ origin, line, column }`, and `main` formats `file:line:col: Clust panic` only when it reports, so release and debug builds keep the same message. Before, each site stored its own formatted string through an inline load/select/store. Over 48 examples and benchmarks, `__text + __const + __cstring` fell from 42,438 to 38,230 bytes at `-O3` (−10%) and from 2,413,387 to 1,409,198 bytes at `-O0` (−42%); run time is unchanged (`promote_param` 0.15 s, `axpy_var` 0.16 s, `collatz` 0.33/0.34 s).

Debug builds (done): the LLVM backend compiles debug builds with `clang -Og` instead of `-O0`. Clust emits no debug information yet, so `-O0` preserved nothing a debugger could use; `-Og` keeps frames and call order while running `mem2reg`, SROA and simple folding. Debug run time against `-O0` and Rust `opt-level=0`: `collatz` 2,976 → 373 ms (Rust 947), `axpy_var` 3,479 → 185 ms (1,386), `array_sum_var` 2,409 → 134 ms (1,108), `promote_param` 2,532 → 160 ms (588), `scalar_writeback` 4,878 → 560 ms (1,883), `vec_reuse` 20 → 21 ms (122). The clang step for 51 examples and benchmarks takes 3.14 s instead of 2.28 s (about 17 ms more per program). When debug information is added, revisit whether `-O0` is needed for stepping.

Pointer attributes (measured, not added): `nonnull`, `align`, `captures(none)` and `dereferenceable` on by-reference parameters, and `noalias` on `Vec` parameters, changed neither machine code nor run time on 21 benchmarks; see [vector axpy and aliasing attributes](../performance/bench/README.md#vector-axpy-and-aliasing-attributes). Add them only with a benchmark that shows a gain.

Large array literals (closed): MIR lowering created one temporary local and one block per literal element, and the per-block initialization and COLI states grew with the number of locals, so pass 3 was quadratic in the literal size. Constant elements and immutable copyable locals are now aggregate operands directly; the LLVM backend emits an all-constant aggregate larger than 16 bytes as a private global copied with `memcpy`, folds constant elements of other aggregates into one constant, and copies large `Use` operands with `memcpy` instead of a first-class load and store. Contract pass 3 for a literal of 256 / 1,024 / 2,048 / 4,096 `i64` elements: 130 ms / 2.38 s / 9.72 s / — before, 1.8 / 2.8 / 3.7 / 5.2 ms after; 1,024 copies of one immutable local: 2.41 s → 6.2 ms. `array_sum_readonly` pass 3 is 4.6 ms (was 2.45 s) and `axpy_var` 7.4 ms (about 10 s). `clang -Og` for the 4,096-element program fell from 1.39 s to the same time as a small program; run time of the benchmarks is unchanged.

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
