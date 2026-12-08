# Native compiler implementation plan (historical)

> **Historical document.** This plan is superseded by [native compiler checkpoints](native-compiler-checkpoints.md), which is the single current plan and status record. Mapping: steps 1 and 7 → checkpoints 1 and 7; step 2 → checkpoint 4; steps 3–4 → checkpoint 3 (the `weak T` qualifier and rejection of application pointers are implemented); step 5 → checkpoints 2 and 5; step 6 → checkpoints 6 and 7.

The target is a systems language with application-level convenience. Prioritize application runtime performance while preserving safety and readable source. Compare clean and incremental build cost separately. This plan records the requested changes to the current language and proposes implementation steps. Examples on this page describe target behavior.

## 1. Establish a behavioral baseline

Record results for the existing compiler, MIR interpreter, native runtime and performance probes before changing syntax. Include class identity, inherited overrides, resource cleanup, weak expiry, indirect calls, async faults and cancellation. Keep the Rust emitter temporarily as a differential oracle. Keep the current scheduling, worker mobility, task lifecycle and platform I/O contracts throughout the migration.

## 2. Infer interface dispatch in the current compiler

Use one interface type spelling everywhere. Extend the existing parameter shorthand expansion to follow type flow through constructors, fields, assignments, returns, closures, generic containers and call chains. For example, if a service stores a Writer supplied by its caller, infer a hidden type parameter on the service and propagate it through any factory forwarding that value. A caller supplying FileWriter can then obtain a specialized service and direct method calls. Preserve relationships between values, independent parameters and inherited overrides.

Compute reusable interprocedural summaries to a fixed point for recursive call groups. Specialize by concrete type arguments, memoize instances and bound code growth. A runtime branch can genuinely select between implementations. For a proven closed set, evaluate a tagged representation and dispatch to specialized arms. For open boundaries, heterogeneous collections or excessive specialization, use a uniform representation and indirect dispatch where the interface contract permits it. Diagnose a call whose required signature cannot be represented safely. A hidden generic cannot make an unknown runtime choice statically known. Keep exported layouts and calling conventions stable across separately compiled callers.

Implement and test this analysis on the existing backend first. Check inferred calls in MIR as well as observable results. Cover forwarding through several functions, recursion, two different instantiations, heterogeneous inputs and a caller compiled separately. Migrate examples, formatters, editor tooling and diagnostics together, then remove the dyn keyword.

## 3. Introduce weak as a type qualifier

Use declarations such as `let observer: weak Node = node;` and `fn watch(node: weak Node)`. Infer creation of a weak handle from an expected weak type in initialization, assignment, arguments and returns. An unconstrained `let x = node;` retains ordinary ownership inference. Define qualifier binding in nested types and reject targets without observable identity. Preserve target identity, expiry and scoped optional access through the existing callback contract. An implicit conversion cannot extend the owner's lifetime. Test expiry before use, moves, multiple weak handles and capture across a suspension. Migrate Weak<T>.new uses and the bundled library.

## 4. Remove raw pointers from Clust source

Inventory pointer and unsafe constructs in applications, bundled std, foreign declarations, examples and tools. Replace public foreign signatures with typed handles, bounded buffers and explicit ownership and retention contracts. Put pointer-only platform operations in trusted native adapters. Contracts for imported functions require an audited implementation. Keep scalar C exports and supported calls usable through the new boundary. Reject raw pointer types, address formation, raw dereference and unsafe pointer blocks at all Clust entry points. Internal addresses remain available to the compiler, runtime and LLVM.

## 5. Make COLI independently verify representation choices

Carry effects, aliases, escape, ownership transfer, return dependencies, identity, suspend liveness and foreign retention in checked summaries. Verify initialization and exactly-once cleanup on normal return, failure and cancellation. Build a conservative owned plan for each supported operation. Reject unverifiable programs before code generation.

For strings, compare borrowed slices with owned storage. For arrays, compare bounded views with owned contiguous buffers and reuse uniquely owned capacity where initialization and destruction permit it. Invalidate views on incompatible mutation or reallocation. Account for retained backing bytes across suspension, including when copying a short immutable slice permits a large request buffer to be released. Materialization must preserve value and identity semantics and cannot silently clone a resource element. Emit plan diagnostics and test forced legal alternatives against reference execution. Start with deterministic rules. Evaluate learned ranking later against the same legal alternatives.

## 6. Generate LLVM IR and retire application Rust emission

Start a minimal LLVM backend as soon as scalar MIR has a verified contract. Lower arithmetic, branches, calls and returns, verify LLVM IR, run LLVM optimization passes, emit target objects and link a runnable executable. Extend coverage to specialized and indirect dispatch, layouts, closures, strings, arrays, weak identity and all cleanup paths. Emit alias and lifetime information only where COLI proves it.

Define an internal ABI with the existing runtime for frame construction, resume, suspension, cancellation, faults, cleanup and I/O completion. Keep frame addresses stable where required, preserve owner affinity and test worker migration under the existing rules. Link the compiled runtime as a library. Cover ordinary CLI file and project builds, execution and static-library exports. Make LLVM the default and remove the Rust source generator and generated Cargo build path after the supported corpus passes through LLVM. Acceptance requires building an application with a prebuilt compiler and runtime without invoking rustc or Cargo.

## 7. Measure the result against Rust

Run the same workloads on the same target CPU with matched build profiles, arithmetic semantics, allocator and inputs. Check outputs before timing. Cover interface forwarding versus a runtime-selected receiver, string slicing with a large retained buffer, array growth and reuse, and ready-queue throughput. For the application gate, run equivalent HTTP → JSON → PostgreSQL → JSON services with identical queries and concurrency, then extract parsing and formatting helpers and repeat. Record throughput, p99, allocations, retained memory, binary size and clean and incremental build times over repeated runs.

Hold LLVM and the runtime fixed when comparing conservative representations with COLI's optimized choices. Compare separately with hand-optimized Rust. Report regressions and workload-specific results. A microbenchmark alone cannot establish application-level parity.
