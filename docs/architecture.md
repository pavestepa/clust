# Compiler architecture

Normative sources, in order of precedence: [SPEC.md](../SPEC.md), the [language transition](language-transition.md); current plan and status: [native compiler checkpoints](native-compiler-checkpoints.md). This document refines them for its topic.

## PURO planner design

The target pipeline retains logical operations in typed HIR and semantic MIR until the compiler knows how their results are used. Prototype this with a side table keyed by MIR values and blocks. Keep the original verified MIR available for fallback. The following interfaces describe the design.

| Concept | Information carried | Example |
| --- | --- | --- |
| Logical value | Typed result and source location independent of storage | Parsed user |
| Demand | What each use needs and how long it needs it | Project ID, compare name, stream bytes, retain user |
| Obligation | Required event or control dependency on each path | Validate name before returning success |
| Representation | Storage, lifetime, access and layout | Scalar ID, internal slice, owned record |
| Transformation | Rewrite with explicit preconditions | Fuse a producer with a reduction |
| Plan | Compatible choices across a region, including conversions and cleanup | Validate each row and accumulate without a list |
| Cost | Estimated work, memory traffic, peak live bytes and code size | Copy a field once or retain its backing buffer |

1. **Analyze.** Propagate demand backward from returns, branches and observable effects. Merge field sets at shared uses and preserve the strongest required lifetime. Iterate loops and recursive summaries to a fixed point, widening to full demand on exhaustion. Track effects separately so an unused result cannot erase a required call or a possible divergence.
2. **Generate.** Use COLI facts about moves, aliases, escape and suspension to filter candidates. Always include the existing verified implementation. Represent required materialization at ABI boundaries explicitly. A shared producer must account for all consumers and execute required effects exactly once.
3. **Select.** For chains and trees, use dynamic programming keyed by node and required output representation. Add local work, child costs and conversion costs. Track overlapping live ranges for peak memory. Partition larger graphs at shared values, loops and opaque calls, then use bounded heuristics. Cap states, alternatives and specializations per region. Resolve ties by stable IDs. Avoid wall-clock cutoffs that change generated code across machines.
4. **Verify.** Independently check each rewrite against its preconditions, path ordering, fault sites and COLI evidence. Lower accepted plans to physical MIR and rerun ownership and cleanup verification before LLVM emission. Discard a failed region and its dependent choices, restoring verified MIR. Cost estimates never authorize a rewrite.
5. **Explain.** Record the source span, demand, obligations, rejected alternatives, selected storage, estimated cost and fallback reason. Cache summaries by semantic inputs, callee summaries, target, options and planner version. Invalidate affected callers on change.

For example, fusing a checked sum into parsing could make an overflow precede a later parse error. If the original parser validates the entire input first, keep the phases separate unless the compiler can prove the same fault order. A wrapping reduction with no visible intermediate effects is a simpler first case.

See the [research checkpoints](native-compiler-checkpoints.md#puro-research-and-implementation) for validation and rollout.

## Current implementation

The application pipeline now has an explicit proof boundary.

1. [COLI contracts](../compiler/core/src/mir/coli/contracts.rs) infer result loans, storage origins and writes on a temporary control-flow graph until the checker converges. This graph uses MIR instructions internally because loan analysis needs branches and unwind edges.
2. COLI consumes the final graph after initialization checks. Only successful loan and move checks produce a validated graph. Lifecycle checks, [MIR verification](../compiler/core/src/mir/verify.rs) and suspension validation precede publication through `check_verified`.
3. The CLI passes this immutable graph to the [PURO baseline](../compiler/core/src/puro.rs). It preserves all operations and reuses suspension facts for runtime selection. Extracting raw MIR consumes the verified wrapper. The LLVM backend rechecks its own transformed graph.

The optional [PURO experiment](../compiler/core/src/puro.rs) builds a whole-program [demand graph](../compiler/core/src/puro/analysis.rs). Backward edges join local definitions and connect by-value arguments to direct parameters. For closed scalar tuple results, demand from every call site flows through a synthetic result slot to each return. A worklist reaches a fixed point across mutually recursive functions. Unknown, borrowed and foreign calls keep conservative operands. Every call, fault and cleanup obligation remains observable.

The [tuple planner](../compiler/core/src/puro/tuples.rs) joins compatible slots along copies, arguments and returns. Each connected component uses the union of consumer masks, including dead reads still present in MIR. Homogeneous tuples of 2–64 plain scalars can retain the original layout, shrink in field order or become a single scalar. Projected writes, views, opaque uses, async functions and indirect signatures pin affected components. Field expressions are already evaluated in separate MIR blocks, so narrowing the aggregate keeps their effects and fault order. Physical MIR goes through verification and suspension validation again.

The [inlining search](../compiler/core/src/puro/search.rs) uses a 0/1 knapsack over at most 128 byte candidates and 4,096 estimated growth units. The score counts exposed direct call sites. Costs use call count times MIR block count or 16 units per bundled match. Ties prefer less growth and then earlier candidates. The bound controls a cost model, not machine-code size or elapsed time.

The [async planner](../compiler/core/src/puro/frames.rs) recomputes eligibility after ABI transformations. A parent can lend one aligned slot to successive direct async scalar leaves. The slot accounts for the native header plus at most 62 scalar locals, eight bytes each including padding. The maximum slot is 512 bytes. The emitter zeroes it before each use. Spawn, recursion, indirect calls and managed child payloads keep independent storage. Status 8 pushes an activation that borrows its parent slot until success, failure or cancellation. Modules using this ABI require the matching `clust_runtime_root_v2` entry. A deleted child allocation cannot suffer an allocator failure. No user cleanup or scheduler transition is removed.

The [byte planner](../compiler/core/src/puro/bytes.rs) recognizes six contracts reserved for bundled `core.bytes` functions. It verifies the scalar types, vector element types and access modes before selecting a plan. The [LLVM emitter](../compiler/core/src/llvm/bytes.rs) checks the signature again after backend transformations. Valid ranges with sufficient existing capacity use bulk memory operations. Growth, aliasing of source and destination descriptors and failed range preconditions use the original MIR. This preserves the source growth schedule, partial progress on allocation failure and panic sites. Matching text has a separate false result on invalid bounds. The HTTP parser uses `core.bytes.scanByte`. PURO lowers it to `memchr` over the initialized suffix and returns the input length when the byte is absent or the offset is at or beyond the end. Arbitrary user loops are outside this rule.

The wrapping reduction experiment accepts only synchronous, view-free unsigned leaf functions with fixed arrays of at most 128 elements. It proposes accumulating indexed writes, then validates both executions with a shared table of symbolic terms. Only concrete indices and branch decisions are allowed. A symbolic input never stands in for a known branch outcome. An unmodeled operation, invalid access, different result expression or more than 8,192 steps rejects the proposal. Each program gets at most 32 attempts. The compiler verifies physical MIR and suspension facts again, reverting to the original graph on failure. This does not prove equivalence for arbitrary MIR.

The table maps the existing compiler. The LLVM emitter uses lifetime and alias information only where Clust can prove the corresponding guarantees. Clang optimizes the IR and generates native code.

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
