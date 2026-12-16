# Compiler architecture

Normative sources, in order of precedence: [SPEC.md](../SPEC.md), the [language transition](language-transition.md); current plan and status: [native compiler checkpoints](native-compiler-checkpoints.md). This document refines them for its topic.

## PURO planner design

PURO is the default optimizer for verified native programs. The compiler retains logical operations in typed HIR and semantic MIR, computes demand from uses and keeps the original verified MIR available for fallback. The following model describes the design. The implemented subset is detailed below.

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
3. The CLI uses the immutable graph's suspension facts for runtime selection. Native emission builds a [PURO physical plan](../compiler/core/src/puro.rs) with the selected overflow policy. The CLI and `llvm::emit_verified` both default to `Mode::Optimize`. The [diagnostic modes](cli.md#puro) keep an explicit comparison path.
4. The backend validates rewritten MIR and storage certificates. A failed planned emission retries the original verified graph directly, without invoking the planner again. For an unchanged graph, the backend can reuse evidence when no exclusivity guards or small mutable value rewrites are pending. Extracting raw MIR consumes the verified wrapper. The low-level raw MIR API verifies its inputs independently and cannot supply COLI evidence to PURO.

### Ownership and compile time

The [call graph](../compiler/core/src/mir/calls.rs) tracks direct calls, view and storage calls and all known indirect targets. [Return origins](../compiler/core/src/mir/returns/view_inference.rs) and [effects on borrowed parameters](../compiler/core/src/mir/effects.rs) use an iterative strongly connected component traversal. In one inference pass each acyclic function sees its callees' final summaries once. Inside a recursive component each round reads the previous round's facts. Only callers of changed summaries need another visit. Return origins retain the 512-round recursion limit. Parameter effects can add at most two bits per parameter. [Suspension](../compiler/core/src/mir/suspension.rs) propagates from declared effects, waits and async indirect calls to callers by reverse reachability. An entirely synchronous graph needs no reverse edges for this pass.

The [COLI checker](../compiler/core/src/mir/coli.rs) preserves the existence of pending runtime guards found during conflict checking. Borrow provenance and backward liveness share one reachable graph. When the input set of a block changes, only predecessors need another transfer. A successful assignment kills the previous value. The unwind path can still read it, and destructor reads stay live. Lifecycle validation traverses the call graph from destructors and includes known indirect targets. Unknown indirect calls retain conservative effects.

[Whole-local initialization](../compiler/core/src/mir/dataflow/roots.rs) tracks one bit per local on entry to each reachable block. A bit is set exactly when every incoming path initializes the local. The first predecessor supplies the initial state. Later inputs intersect it. Initialization sets the bit, consumption clears it, and call arguments transfer on both return edges. A destination initializes only on success. A partial write or move requires the sparse move-path solver, as does a dense table larger than 8 MiB. With whole-local changes the state of any projection equals that of its root. The two solvers can therefore compare the same ordered list of invalid reads, which debug builds assert for each eligible graph.

The checker takes rollback snapshots before checking declarations and speculative representations. [Generic tables](../compiler/core/src/check/generics.rs) share each snapshot through reference counting and copy a table on the first write while shared. This is compiler bookkeeping. It adds no reference counting to generated programs.

### Demand and physical planning

The [PURO planner](../compiler/core/src/puro.rs) builds a whole-program [demand graph](../compiler/core/src/puro/analysis.rs). Backward edges join local definitions and connect by-value arguments to direct parameters. For closed scalar tuple results, demand from every call site flows through a synthetic result slot to each return. A worklist reaches a fixed point across mutually recursive functions. Unknown, borrowed and foreign calls keep conservative operands. Every call, fault and cleanup obligation remains observable.

The [tuple planner](../compiler/core/src/puro/tuples.rs) joins compatible slots along copies, arguments and returns. Each connected component uses the union of consumer masks, including dead reads still present in MIR. Homogeneous tuples of 2–64 plain scalars can retain the original layout, shrink in field order or become a single scalar. Projected writes, views, opaque uses, async functions and indirect signatures pin affected components. Field expressions are already evaluated in separate MIR blocks, so narrowing the aggregate keeps their effects and fault order. Physical MIR goes through verification and suspension validation again.

The [inlining search](../compiler/core/src/puro/search.rs) uses a 0/1 knapsack over at most 128 candidates and 4,096 estimated growth units. The score counts exposed direct call sites. Costs use call count times MIR block count or 16 units per bundled match. Arithmetic leaves with two to eight direct calls qualify when a parameter used in a divisor or comparison receives literal integers across those calls. This only requests LLVM inlining. The hint supplies no value or range proof. Ties prefer less growth and then earlier candidates. Remaining budget can inline a single call per borrowed-range consumer where the caller forwards its own readonly byte parameter. The planner excludes recursive edges and unresolved indirect calls in that search. The bound controls a cost model, not machine-code size or elapsed time.

The [async planner](../compiler/core/src/puro/frames.rs) walks direct suspending calls from leaves to callers after ABI lowering. A suspended parent can lend one aligned slot to successive direct scalar children. Each eligible activation costs two header words plus one word per scalar local plus its largest embedded child. Sibling lifetimes are disjoint. Nested lifetimes add. The limit is 512 bytes per borrowed subtree. Recursive dependencies never become ready. Spawned jobs, indirect calls and managed payloads keep independent storage. A heap parent can still lend a slot to an eligible child. The emitter zeroes a slot before reuse. Status 8 keeps the parent alive until success, failure or cancellation. Modules using this ABI require the matching `clust_runtime_root_v2` entry. Scheduling and user cleanup remain in place.

The [byte planner](../compiler/core/src/puro/bytes.rs) recognizes six contracts reserved for bundled `core.bytes` functions. It verifies the scalar types, vector element types and access modes before selecting a plan. The [LLVM emitter](../compiler/core/src/llvm/bytes.rs) checks the signature again after backend transformations. Valid ranges with sufficient existing capacity use bulk memory operations. Growth, aliasing of source and destination descriptors and failed range preconditions use the original MIR. This preserves the source growth schedule, partial progress on allocation failure and panic sites. Matching text has a separate false result on invalid bounds. The HTTP parser uses `core.bytes.scanByte`. PURO tests the first eight bytes in parallel only when the initialized suffix contains at least eight bytes. The first nonzero byte of the comparison mask gives the first match, counting zero bits from the end appropriate to the native byte order. Short suffixes and prefix misses use `memchr` on the initialized suffix. A hit is in the half-open interval from the offset to the length. The emitted range facts hold only on that edge. Absence and offsets at or beyond the end return the length. The same primitive can implement a user-defined function after the induction check below.

The wrapping reduction experiment accepts only synchronous, view-free unsigned leaf functions with fixed arrays of at most 128 elements. It proposes accumulating indexed writes, then validates both executions with a shared table of symbolic terms. Only concrete indices and branch decisions are allowed. A symbolic input never stands in for a known branch outcome. An unmodeled operation, invalid access, different result expression or more than 8,192 steps rejects the proposal. Each program gets at most 32 attempts. The compiler verifies physical MIR and suspension facts again, reverting to the original graph on failure. This does not prove equivalence for arbitrary MIR.

### Verified sequence regions

The [planner](../compiler/core/src/puro/regions.rs) recognizes a fresh bundled vector constructor through a bounded chain of ownership transfers. The [use graph](../compiler/core/src/puro/regions/graph.rs) requires a unique definition of the owner, a single receiver loan per use and a known consumer of each loan. A plan must explain every use, including early exits, indirect observations and unwind paths. Ambiguity retains the original operations. Recognition uses MIR and reserved library contracts. Application function names and input data play no part.

The [consumer checker](../compiler/core/src/puro/observer.rs) symbolically executes the entry, a loop guard at an arbitrary index, the body, the back edge and each possible return. It accepts a guarded read of the current element only inside the loop. The index must advance by exactly one and all other incoming symbols except the accumulator must be invariant. The guard proves the increment cannot overflow. The induction begins at zero for folds and the supplied offset for searches. A search must return the first equal index or the input length, including offsets past the end. A byte count starts at zero. The match path must increment the counter once and the other path must preserve it. Both advance the index once. At the top of an in-bounds iteration the count cannot exceed the index, so the checked increments are safe even at the last element. The emitted reduction has no branch on the byte value. Changed strides, unmodeled instructions and effects invalidate the recurrence. Local folds additionally require a single entry, literal seeds and an unobserved exit index.

A synchronous wrapper of a proven fold can forward the result summary and its original diagnostic span. The wrapper must take one readonly vector, reborrow that same input, make one direct call and return the integer unchanged. Its normal and failure paths must have no other observable action. The walker examines at most 32 blocks per wrapper. A cycle of forwarders without a proven consumer cannot establish a summary.

| Plan | Invariant and physical implementation | Examples of rejection |
| --- | --- | --- |
| [Streaming](../compiler/core/src/puro/regions/stream.rs) | Each scalar holds the left fold of exactly the pushes that reached this point. Seed at construction, update at every successful producer site and reuse the state at every prefix query. Share identical recurrences. Count, bitwise operations and wrapping integer addition, subtraction and multiplication keep input order. Field extraction follows all tuple construction effects. | Reordering, hidden mutation, capacity queries, mixed unproved observers and a ninth distinct state |
| Bounded checked sum | The [range analysis](../compiler/core/src/puro/ranges.rs) proves an upper bound on **every** unsigned prefix by checking `seed + max_pushes * max_term` in checked u128 arithmetic. If this fits the destination, update a single checked accumulator at each push. | Possible overflow, unbounded terms, multiple push sites, aliased counter or re-entry through another loop. Use deferred evaluation when eligible. |
| Deferred checked sum | An unsigned helper sum holds a prefix and one pending term, initially the seed and zero. Commit that term only when it fits in the remaining range. Otherwise freeze the first overflowing pair. The original observation performs the checked addition using the helper's source span and the caller's unwind edge. Earlier producer failures and paths without a query cannot see deferred overflow. | Extra checked arithmetic, signed checked sums and inline checked sums |
| Scalar column | A random-access tuple vector can store one integer field when all element loans end in a copy of that same field. Specialized push and set extract the field from the original argument. Indexed reads keep length checks and address the scalar directly. Separate owners may use different columns of the same logical type. | Whole-element use, loans escaping the region, two observed fields or unknown methods |
| Stack vector | Propagate the maximum push count across control-flow joins. Reset at the constructor. The general limit is 32 integer elements or 256 bytes. A separate proof permits a literal reservation of up to 2,048 payload bytes if the only push follows the true edge of a fresh length test against that exact limit. Require a unique incoming path back to the read with no intervening call. Indexed writes preserve length. Redirect accesses to a separate descriptor, store pushes directly into the slot and leave the owner empty for cleanup. | Unbounded paths, extra pushes in the guarded case, exposed capacity and non-copy reads |
| Borrowed bytes | A forward state check proves exactly one successful append from a read-only parameter before all reads. A bounded transitive reader check excludes mutation, identity and escape. Check offset and remaining length before forming a pointer. On invalid input use the original append and unwind path. The borrowed descriptor has no destructor. | Suspension, mutable backing, repeated append, unknown reader or unchecked exclusivity |
| Early release | After a successful copy from a fresh owned byte array, follow all successors until the source lifetime ends. If a suspension is reachable and no source access or escaping loan remains, end source storage on the success edge. Keep the independent field alive. | Later reads, possible re-entry before retirement and operations that might retain a loan |

The search admits up to 128 alternatives for functions with at most 2,048 blocks. Each owner's alternatives form one multiple-choice knapsack group. At each capacity the recurrence takes the best of keeping the previous row or adding one alternative to a smaller capacity in the previous row. Thus two layouts can never be selected for a single owner. The 512-unit regional budget is separate from the byte inlining budget. Scores approximate saved traffic and allocation work. Costs approximate added work and storage. The [exhaustive tests](../compiler/core/src/puro/search.rs) check the optimum for small instances of this score. Actual machine time, cache behavior and overlapping memory lifetimes require empirical evaluation.

Rewritten MIR passes verification and must retain the original suspension summary. The LLVM backend reconstructs storage certificates after ABI lowering and rejects a different set of accesses or bounds. A failed validation falls back to the original graph. The induction arguments assume valid Clust ownership contracts, representable logical lengths and successful allocation for the original execution. Removing an allocation can remove its out-of-memory failure. Neither the checker nor differential testing proves equivalence for arbitrary MIR or universal performance optimality. See [native tests](../cli/tests/commands/puro_regions.rs) and [the experiments](../performance/logquery/README.md).

### Checked loop planning

The range analysis traces a single-entry cycle with a pre-test on an unsigned counter, one straight successful path and one latch. It starts with unconstrained header values. The true edge of `i < limit` refines copies of the tested value. Every successful latch must set the counter to its entry value plus a positive constant under checked arithmetic. With one push after the test, even an iteration that faults after pushing cannot take the total above the upper bound on the limit. Side entries, re-entry after exit or unwind, and unmodeled writes invalidate the proof. Field, mask, cast, remainder and arithmetic bounds describe successful evaluations only. Overflow in the bound calculation discards the proof.

PURO also compares that first trace with a trace starting from the backedge bounds. When the second trace can prove more additions or multiplications safe, PURO copies the guard and one body before the original header. The zero-trip exit, operand order, source spans and unwind edges survive. LLVM receives checked arithmetic on both paths. This decision applies to scalar loops independently of vector planning.

On AArch64, compact checked loops with a literal limit of at least 64 and multiplication, division or remainder can receive an LLVM unroll hint. The estimate charges more for division and unresolved overflow branches. It chooses eight copies for at most eight units per iteration or four for at most sixteen. This estimate guides code generation only. LLVM controls legality and tail handling. A module permits up to 256 additional MIR blocks for peeling and 512 estimated units for these hints. The pass looks at up to 16 candidate headers per function, 96 blocks per path and 2,048 blocks and locals per function. It selects at most one such loop per function and skips suspension, specialized storage layouts and byte plans.

Set `CLUST_PURO_EXPLAIN=1` to see the prefix bound or deferral, peel cost and unroll hint. The [controlled comparison](../performance/results/2026-12-16/puro-ranges/README.md) includes the same scalar operations with and without a collection.

### Compiler boundaries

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
