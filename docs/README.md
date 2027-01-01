# Clust Language Documentation

## Document precedence

1. [SPEC.md](../SPEC.md) is the primary normative specification.
2. The [language transition](language-transition.md) is a normative amendment describing the target language; it supersedes conflicting Foundation 1.0 provisions.
3. [Native compiler checkpoints](native-compiler-checkpoints.md) is the single current delivery plan and status record.
4. The current documents below refine these sources for one topic each. Historical documents are kept as records and are not normative.

The [compiler in Clust](../compiler/README.md) uses [A8.4](cli.md#semantic-planning) and [PURO](cli.md#puro) by default. The LIRA cache is optional. P14 stays disabled. See [compiler selection](cli.md#commands), [current status](native-compiler-checkpoints.md#native-default-28-december-2026) and [open tasks and research questions](todo/README.md). See the [live Todo benchmark](../performance/results/2026-12-16/puro-backend/live/README.md), [PURO research and implementation plan](native-compiler-checkpoints.md#puro-research-and-implementation), [planner design](architecture.md#puro-planner-design), [application experiment](language-transition.md#application-performance-experiment), [LogQuery and Rust experiments](../performance/logquery/README.md), [checked parity benchmarks](../performance/parity/README.md) and [examples](../examples/README.md).

## Current documents

Start with [default application behavior](semantics/behavior.md#default-application-behavior) and try the examples for [objects](../examples/application_semantics/main.cl) and [linked tasks](../examples/linked_tasks/main.cl). The [COLI checkpoint record](native-compiler-checkpoints.md#default-coli-application-semantics) covers adoption, test results, measurements and remaining limits.

| Document | Purpose |
| --- | --- |
| [Native compiler checkpoints](native-compiler-checkpoints.md) | Current plan: implemented behavior, remaining checkpoints, build-time budget and acceptance tests. |
| [Native PURO across functions](architecture.md#native-puro-across-functions) | How field demand, layout, streaming, storage checks and shared snapshots work in the native compiler. |
| [PURO experiments, 25 December](../performance/results/2026-12-25/puro-round2/README.md) | [First pass](../performance/results/2026-12-25/puro-global/README.md), second-pass comparisons with COLI and Rust, [Todo workload length](../performance/results/2026-12-25/puro-round2/README.md#todo-workload-length) and [reproduction steps](../performance/puro-global/round2/README.md). |
| [Task index](todo/README.md) | Individual tasks, research hypotheses, controls and acceptance checks. Start with [native coverage](todo/native-backend-coverage.md), [the runtime port](todo/runtime-in-clust.md) and [compiler performance](todo/compiler-performance.md). |
| [Compiler port and measurements](research/compiler-in-clust.md) | Rust reference, phase comparisons, checkpoints and recovery, bootstrap and PURO measurements. See the [current handoff](native-compiler-checkpoints.md#compiler-in-clust-experiment). |
| [Cross-function storage and database results](../performance/results/2026-12-16/puro-db/README.md) | Connected array layouts, mutable field updates, arena reuse and weak identities compared with earlier Clust builds and Rust. |
| [Field paths and storage](../performance/results/2026-12-16/puro-graph/README.md) | Indexed graph traversal, field reads across calls, capacity selection and native controls against Rust. |
| [COLI and checked loops](../performance/results/2026-12-16/puro-ranges/README.md) | Current interprocedural analysis, checked sum diagnostics and controlled comparisons with handwritten Rust. |
| [PURO generalization study](puro-generalization.md) | Research prototype and evidence for nested layouts, interprocedural reductions, concurrent lifetimes and storage selection. |
| [Implementation status](implementation-status.md) | Tested behavior and conservative restrictions of the current compiler. |
| [Syntax](syntax.md) | Source syntax, core forms and supported boundaries. |
| [Types and members](semantics/types.md) | Nominal types, field typing, member visibility, and constructor signatures. |
| [Construction](semantics/construction.md) | Always-public `new`, base initialization, definite initialization, and cleanup obligations. |
| [Inheritance and polymorphism](semantics/inheritance.md) | Class subtyping, actual-class dispatch, base calls, and complete-object preservation. |
| [Ownership and lifetimes](semantics/ownership.md) | COLI obligations for reading, mutation, ownership transfer, lifetimes, and placement. |
| [Closures and weak references](semantics/closures-and-weak.md) | Capture, escape, exclusive access and `weak T` identity contracts. |
| [Runtime invariants](runtime-invariants.md) | Storage, dispatch, cleanup and weak-access safety obligations of generated code. |
| [Native continuation runtime](native-continuations.md) | Implicit suspension, task lifecycle, I/O drivers and current boundaries. |
| [Runtime optimizations](runtime-optimizations.md) | Frame reuse, worker selection, batched ring submission and [adaptive scheduling](runtime-optimizations.md#combined-transfers-and-adaptive-scheduling). |
| [Native PURO Todo server](native-compiler-checkpoints.md#puro-async-runtime-and-scheduling) | [Why R345c became the default](native-compiler-checkpoints.md#why-r345c), [measurements against R2, Hyper and standalone ARM64](../performance/results/2026-12-25/async-combined/README.md) and [build checks](../performance/todo/README.md#verify-the-native-puro-default). |
| [R7 through R13](native-compiler-checkpoints.md#r7-through-r13-specialization-study) | [Scope of the runtime changes](runtime-optimizations.md#bounded-request-and-reply-streams), [HTTP and binary measurements](../performance/results/2026-12-26/stream-specializations/README.md) and [reproduction](../performance/specializations/README.md). |
| [Semantic planning](semantic-planning.md) | [LIRA, SEAL and ARCO](semantic-planning.md#lira-seal-and-arco) share the [A checkpoints](native-compiler-checkpoints.md#lira-seal-and-arco). [S0–S6](native-compiler-checkpoints.md#semantic-planning) for algorithm selection and [U0–U3](native-compiler-checkpoints.md#generalizing-semantic-planning-before-coli) for conditional discovery before COLI. [V0–V3](native-compiler-checkpoints.md#typed-symbolic-analysis) add typed bounds, nested fields and path-sensitive loops. Comparisons for [U](../performance/results/2026-12-26/universal/README.md), [V](../performance/results/2026-12-26/symbolic/README.md), [A0–A3](../performance/results/2026-12-27/architecture/README.md), [A4–A6](../performance/results/2026-12-27/advance/README.md), the [A7 release review](../performance/results/2026-12-28/review/README.md) and the fragment studies [A8.1](../performance/results/2026-12-28/fragments/README.md), [A8.2](../performance/results/2026-12-28/entries/README.md), [A8.3](../performance/results/2026-12-28/composition/README.md) and [A8.4](../performance/results/2026-12-28/reuse/README.md). |
| [Automatic service plans](semantic-planning.md#automatic-service-plans) | [F0 through F3](native-compiler-checkpoints.md#automatic-service-plans) combine typed byte handlers with explicit host contracts. Results for [frame and store selection](../performance/results/2026-12-27/services/README.md), [direct byte transfers](../performance/results/2026-12-27/buffers/README.md) and [buffer pricing](../performance/results/2026-12-27/selection/README.md). |
| [PURO across five workloads](native-compiler-checkpoints.md#puro-across-five-workloads) | [ClustKV, ClustMQ, ClustLog, ClustWorld and compiler results](../performance/results/2026-12-26/puro-universality/README.md) against Rust, C++ and handwritten ARM64. [Reproduction and scope](../performance/universality/README.md). |
| [Five native PURO rules](native-compiler-checkpoints.md#five-compiler-transformations) | [T1–T4 defaults and T5 review](../performance/results/2026-12-26/puro-default/README.md), [rule experiments](../performance/results/2026-12-26/puro-trials/README.md) and [paired timings against every control](../performance/results/2026-12-26/puro-trials/comparison.csv). |
| [Foreign function interface](ffi.md) | C ABI imports and exports, `unsafe*`, raw pointers, owned slots, record layout, C callbacks, atomic words and linked libraries. |
| [CLI and project manifests](cli.md) | Executable commands, backends, FFI link paths and bundled library modules. |
| [Console applications](stdlib-console.md) | Streams, files, paths, command-line arguments, child processes, clocks, logging and testing. |
| [Extended standard library](stdlib-extended.md) | Regular expressions, compression, CSV, XML, dates, time zones, templates, cryptography, SQL and profiling. |
| [Network services](stdlib-network.md) | TCP, UDP, Unix sockets, DNS, TLS, HTTP/1.1, URL parameters, JSON and a concurrent REST server. |
| [Standard library concurrency](stdlib-concurrency.md) | Channels, scoped locks, atomics, cancellation, selection and bounded task groups. |
| [Standard library migration inventory](stdlib-migration.md) | Existing APIs, bootstrap dependencies, and removal gates. |
| [Compiler architecture](architecture.md) | Compiler boundaries and the module owning each feature. |
| [Value and class semantics decision](decisions/value-and-class-semantics.md) | 8 December 2026: no views or dereference; value types copy, classes are reference-like; the [behavior revision](semantics/behavior.md) supersedes assignment and withdraws Cell. |
| [Research: `var` rebinding and performance](research/var-rebinding.md) | 9 December 2026, non-normative: cost of promotion, rebinding and `var` parameters, with measurements and a recommended design. |
| [Research: a single active reference](research/single-active-reference.md) | 9 December 2026, non-normative: making every reference exclusive, reads included; corpus breakage, runtime check vs dropping `noalias`, measurements against Rust and a recommendation. |

## Historical documents

| Document | What it records |
| --- | --- |
| [Native compiler plan](native-compiler-plan.md) | Original seven-step LLVM migration plan, superseded by the checkpoints. |
| [Stage 1 checklist](stage-1.md) | Early formalization checklist. |
| [Approved MVP decisions](mvp-decisions.md) | Q01–Q10 answers; result syntax and the unsafe policy are superseded. |
| [MVP questions](mvp-questions.md) | Original questionnaire. |
| [MVP assessment](mvp-assessment.md) | Early implementation assessment. |
| [Rust integration](rust-interop.md) and [plan](rust-interop-plan.md) | Retired Rust import mechanism and archived CLI profiles. |

## Reading the Status

- **Defined core:** a rule is specified for the documented subset, including the initial `Animal`/`Cat` example.
- **Partial:** architectural guarantees or initial rules exist, but the general formalization is incomplete.
- **Open:** no final language rule has been chosen; examples or possible lowerings must not be treated as a decision.

`MUST`, `MUST NOT`, `SHOULD`, and `MAY` have the meanings defined in SPEC.md. Requirements in these documents refine that specification within their stated scope. Open questions do not override existing guarantees.

The runnable source examples use the current grammar and ownership rules. Target-only examples are labeled separately. Semantic validation tables are requirements, not claims that the current pipeline implements every rule. See [implementation status](implementation-status.md).

Implementation guides: [compiler architecture](architecture.md) and [historical Rust interoperability plan](rust-interop-plan.md).
