# Clust tasks and research questions

The [checkpoint record](../native-compiler-checkpoints.md#research-backlog) owns delivery order, status and rollout decisions. Each file below describes one task, its starting evidence and how to assess the result. A research question can close with a negative result. Proposed language changes remain subject to the [specification](../../SPEC.md) and [transition](../language-transition.md).

## Main goals

1. [Complete native backend coverage](native-backend-coverage.md) — Run the supported application profile directly through LLVM.
2. [Rewrite the runtime in Clust and measure performance](runtime-in-clust.md) — Port the scheduler and I/O paths while keeping a matched Rust control.
3. [Reduce compiler memory use and compilation time](compiler-performance.md) — Finish C9 and identify which compiler phases account for regressions.

## Browse by topic

- [Compiler optimization research](#compiler-optimization-research)
- [PURO hypotheses and controls](#puro-hypotheses-and-controls)
- [Native backend and release checks](#native-backend-and-release-checks)
- [C9 ownership and lifetime questions](#c9-ownership-and-lifetime-questions)
- [Runtime and service experiments](#runtime-and-service-experiments)
- [Language work and open proposals](#language-work-and-open-proposals)
- [Standard library migration](#standard-library-migration)

## Shared experiment controls

- State the hypothesis, primary metric and rejection condition before timing. Isolate each change, then test combinations against the current direct configuration.
- Pin revision, workload, target, toolchain, overflow policy, runtime and concurrency. Record the compiler build configuration separately from the application's PURO setting. Use the [CLI options](../cli.md#commands) to identify both.
- Verify outputs, diagnostics, effects, fault order, cancellation and cleanup before comparing speed. Mark unsupported or blocked cases separately. Keep derived probes distinct from behavior actually exercised inside the compiler.
- Measure elapsed time, peak live payload, process RSS and cumulative allocation traffic separately. Keep instrumentation outside timed runs. Report raw samples, medians, dispersion and regressions. Use the [application build budget](../native-compiler-checkpoints.md#build-time-and-code-size-budget) and the [C9 protocol](../research/compiler-in-clust.md#c9-performance-and-limits) for their respective workloads.
- Publish results under `performance/results/<date>/` and link them from the checkpoint record. Keep the simpler verified plan when the measured difference is inconclusive.

## Compiler optimization research

| Task | Scope |
| --- | --- |
| [Recompute only affected functions](incremental-analysis.md) | Measure work after local edits and changes to dependencies. |
| [Adapt array capacity to argument counts](adaptive-array-capacity.md) | Compare initial reservations, growth frequency and copying costs. |
| [Reuse unchanged ownership and return contracts](contract-reuse.md) | Avoid repeated inference within a compilation. |
| [Select data representations from observed use](data-representation.md) | Compare rows, columns, packing and deferred copies on identical inputs. |
| [Reclaim allocations with a common lifetime](region-allocators.md) | Release storage in groups while preserving individual cleanup. |
| [Fuse compatible compiler passes](pass-fusion.md) | Remove redundant graph visits and intermediate collections. |
| [P12 — Reduce intermediate LLVM output storage](p12-llvm-output.md) | Test segmented output while preserving validation and retry behavior. |
| [P14 — Evaluate compiler plan selection on unseen projects](p14-plan-selection.md) | Test the offline selector against fixed plans at equal rule budgets. |

## PURO hypotheses and controls

| Task | Scope |
| --- | --- |
| [Measure what demand analysis adds to LLVM](demand-vs-llvm.md) | Isolate removal of intermediate data beyond LLVM optimization alone. |
| [Choose when to copy a retained slice](copy-timing.md) | Test whether early copies release large backing buffers sooner. |
| [Compare regional planning with local rules](regional-planning.md) | Measure the cost and benefit of planning across shared producers. |
| [Test PURO after refactoring and project growth](project-scaling.md) | Measure clean builds and one-function edits on large projects. |
| [P6 — Compare learned and deterministic ranking](learned-ranking.md) | Evaluate an optional offline model on verified alternatives. |
| [Extend field and lifetime summaries across calls](interprocedural-demand.md) | Follow multiple consumers, indirect targets and escaping descriptors. |
| [Connect JSON validation, projection and encoding](json-pipeline.md) | Reduce intermediate data on a complete HTTP route. |
| [Evaluate independent accumulators and SIMD on more loops](loop-optimization.md) | Measure nonperiodic reductions and scaled arithmetic by target. |
| [Separate LLVM optimization and linking costs](llvm-build-cost.md) | Identify downstream build costs before changing tool integration. |

## Native backend and release checks

| Task | Scope |
| --- | --- |
| [Maintain a differential application corpus](native-corpus.md) | Track which implementation and backend each case exercises. |
| [Finish aggregate replacement and partial moves](aggregate-cleanup.md) | Track initialized elements through borrowed and nested projections. |
| [Preserve weak identity across inheritance](inherited-weak-identity.md) | Make base views, moves and concrete owners share one lifetime. |
| [Complete typed foreign ownership boundaries](foreign-contracts.md) | Specify retention, release and failure for every foreign handle. |
| [Finish long-range interface inference](interface-inference.md) | Preserve concrete receiver information through factories and recursion. |
| [Complete standalone COLI storage planning](coli-storage.md) | Prove legal storage choices before PURO ranks them. |
| [Lower owned file requests to native frames](native-file-io.md) | Support the file request aggregate and its buffer lifetime. |
| [Support nested suspended calls in TCP tasks](nested-continuations.md) | Keep parent and child storage valid until I/O and cancellation finish. |
| [Support remaining native spawn signatures](native-spawn.md) | Lower synchronous job submissions and owned arguments safely. |
| [Complete native scalar formatting](scalar-output.md) | Make floating-point printing available on the LLVM path. |
| [Qualify the packaged compiler and service](native-acceptance.md) | Run the release checks against equivalent HTTP and database workloads. |

## C9 ownership and lifetime questions

| Task | Scope |
| --- | --- |
| [Test independent strong owners](strong-owners.md) | Distinguish shared ownership from navigation by index. |
| [Test mutable links across branches and backedges](mutable-links.md) | Check alias visibility and rejection of conflicting loans. |
| [Verify per-element cleanup with independent allocation counts](element-destruction.md) | Check resource arrays on growth, partial construction and panic. |
| [Prove buffer lifetimes across task boundaries](cross-task-lifetimes.md) | Determine the first safe reuse point after joins and cancellation. |
| [Resolve the weak-vector LLVM discrepancy](weak-vector-unwind.md) | Fixed on the global PURO branch. Preserve the two-emitter regression tests. |

## Runtime and service experiments

| Task | Scope |
| --- | --- |
| [Validate native I/O drivers on their target systems](io-driver-validation.md) | Separate real io_uring execution from readiness fallback. |
| [Define discard behavior for owned task results](resource-task-results.md) | Extend task results beyond plain data with safe failure handling. |
| [Define lexical task groups](task-groups.md) | Make descendant draining explicit at scope exit. |
| [Specify channel ownership and cancellation](channels.md) | Test bounded communication and backpressure across tasks. |
| [Prove phase mobility and measure dispatch cost](worker-mobility.md) | Keep pinned frames owner-local and avoid costly short offloads. |
| [Compare direct calls, stackless frames and private stacks](frame-placement.md) | Evaluate placement with equal cancellation and ownership rules. |
| [Explain PostgreSQL tail latency before tuning the pool](postgres-latency.md) | Separate admission delay, query service time and wakeup cost. |

## Language work and open proposals

| Task | Scope |
| --- | --- |
| [Align declaration syntax across the toolchain](declaration-revision.md) | Audit aliases, methods, aggregates and literal syntax together. |
| [Extend COLI coverage](coli-local-aliases.md) | Preserve the [default application rules](../native-compiler-checkpoints.md#default-coli-application-semantics) and prove more cases involving conditional stores, loop reuse and field access. |
| [Verify array aliasing and explicit copies](array-assignment.md) | Protect reference semantics and the Copy requirement. |
| [Complete erased capability dispatch](capability-dispatch.md) | Preserve independent capabilities at generic and erased boundaries. |
| [Extend shared state to named payloads](shared-state.md) | Choose synchronization from proven publication and update behavior. |
| [Extend transitive callable effect inference](effect-inference.md) | Prove when a callback may be retried, fused or moved. |
| [Bound dynamic string retention](string-retention.md) | Release dynamic joins when their final observer disappears. |
| [Evaluate ordered collection operations](collection-semantics.md) | Define eager order, short-circuiting and safe fusion. |
| [Evaluate opt-in logical reflection](logical-reflection.md) | Expose schema without constraining physical storage. |
| [Bound compile-time evaluation](constant-evaluation.md) | Distinguish required constants from optional folding. |

## Standard library migration

| Task | Scope |
| --- | --- |
| [Extend Option and Result operations](result-operations.md) | Test error propagation and resource cleanup through callbacks. |
| [Generalize numeric library contracts](numeric-library.md) | Test boundary values in checked and wrapping modes. |
| [Move portable collection storage policy to Clust](portable-collections.md) | Reduce the privileged boundary for growth and element transfer. |
| [Complete portable text processing](text-library.md) | Define UTF-8 conversion, parsing, formatting and output behavior. |
| [Specify clocks and durations](time-library.md) | Give timers a portable monotonic time contract. |
| [Complete filesystem and streaming I/O](filesystem-streams.md) | Extend file contracts beyond bounded offset requests. |
| [Extend the public networking library](networking-library.md) | Compare socket wakeups and verify platform behavior under resource pressure. |
| [Define process and environment access](process-library.md) | Support CLI programs through public APIs. |
| [Verify the public standard library](stdlib-conformance.md) | Run a CLI text processor, a concurrent TCP service and a filesystem pipeline. |
| [Retire historical adapters after conformance](legacy-adapters.md) | Preserve the reference compiler and benchmark evidence. |
