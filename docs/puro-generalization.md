# Extending PURO across data, calls and tasks

Research note, 16 December 2026. The baseline is `054240b`. This study leaves the shipping compiler unchanged. The [experiment](../performance/puro-study/README.md) contains a patch for an isolated compiler build. The [measurements](../performance/results/2026-12-16/puro-study/README.md) report both improvements and failures against Rust. The [native checkpoints](native-compiler-checkpoints.md) remain the delivery plan.

**Follow-up.** The [implementation report](../performance/results/2026-12-16/puro-ranges/README.md) covers the subsequent COLI changes, forwarding in the default compiler and a controlled investigation of the manual Rust sum. The [field and storage report](../performance/results/2026-12-16/puro-graph/README.md) covers the next implementation in the default compiler. The [database report](../performance/results/2026-12-16/puro-db/README.md) covers the subsequent extension across owners, writes and weak references. The 512-helper failure, single-column restrictions and prototype timings below apply to the historical snapshot.

## Decision

Keep COLI as the authority for legal ownership and keep verified MIR as the input to PURO. The most useful generalization is to let the optimizer follow a particular use of a value across a field path, a call and a suspension. Today, each pass gathers a different subset of those facts. The compiler loses opportunities even when all information is locally available.

For example, consider a request with two independent fields copied out of a large input. A synchronous reader can often borrow both. A request suspended with both fields live may be better off copying 96 bytes and releasing a megabyte. A later signature check over the original packet forces retention. An outstanding kernel operation may require stable storage even if there is no later source read. These four decisions need different lifetime facts for the same logical type.

The prototype implements three deliberately narrow changes. It propagates proven reductions through forwarding functions, packs selected leaves of nested tuples into a smaller row and retires a dead source after multiple copies. The native backend already supports all three physical mechanisms. Extending them needs stronger proof of eligibility. The results warrant independent review and integration one change at a time.

## What breaks today

| Question | Existing implementation | Evidence and consequence |
| --- | --- | --- |
| Which part of a value is needed? | [Demand analysis](../compiler/rust/core/src/puro/analysis.rs) tracks a 64-bit set of top-level fields, indexed access and full demand. [Tuple planning](../compiler/rust/core/src/puro/tuples.rs) joins one layout across connected internal slots. | A nested path can become full demand. A caller needing a complete object can widen every call. Identity, observable destruction and public ABI can legitimately require the full value. |
| Can a collection disappear? | [Consumer analysis](../compiler/rust/core/src/puro/observer.rs) proves a loop. The [stream planner](../compiler/rust/core/src/puro/regions/stream.rs) uses a summary indexed by the immediate callee. | An extra readonly forwarding function loses the reduction. A late LLVM inline cannot recover an opportunity already missed in PURO. |
| Which fields need random access? | The [region graph](../compiler/rust/core/src/puro/regions/graph.rs) recognizes fresh vector owners with closed uses. Its column proof requires one integer field. | Reading a second field of an eight-field row keeps all eight. Earlier tuple narrowing alone cannot change the allocated vector stride. |
| When can a packet die? | The same graph accepts one append from the source before a suspension. [Suspension liveness](../compiler/rust/core/src/mir/suspension.rs) joins normal and unwind paths. | A second independent append disqualifies the early-release candidate. Last syntactic mention alone would be unsound for loops, loans, cancellation and pending I/O. |
| Who can run concurrently? | [Frame planning](../compiler/rust/core/src/puro/frames.rs) shares storage across eligible sequential children, up to 64 words. [Shared cells](../runtime/src/shared.rs) use a word atomic or a mutex-protected record. | Two spawned siblings can overlap. A parent slot that suffices for sequential calls can corrupt concurrent tasks. Replacing a record lock with independent atomics can expose a torn snapshot. |
| What does the optimizer minimize? | [Search](../compiler/rust/core/src/puro/search.rs) scores at most 128 candidates. [Regions](../compiler/rust/core/src/puro/regions.rs) group alternatives per owner under 512 cost units. Inlining has a separate 4,096-unit budget. | This solves the stated additive problem for admitted choices. It cannot represent the peak of overlapping live owners or a conversion paid only when a consumer changes layout. |

## Three tested changes

### Reuse a proven observer across calls

The transformation starts only from a consumer for which the current induction check already proves a fold. A forwarding edge requires a nonsuspending function with one readonly vector parameter, an integer result, a chain of reborrows of that parameter, one direct call and an unmodified return. Only storage endings and control transfers may lead to panic propagation. Unknown calls, branching, modified results, owned temporaries and arbitrary cleanup stop propagation.

For every valid input sequence, the wrapper returns the same integer or propagates the same failure as its target. A reverse worklist copies the existing fold summary and checked addition span to verified callers. The base case is the original proof. Each added edge preserves it. A cycle of forwarders has no seed. The propagation step costs linear time in candidate functions and edges after local validation. The prototype bounds each wrapper at 32 blocks and checks its short unwind paths separately.

This is sufficient for a chain of 256 helpers. It does not justify inlining a function that logs, selects one of several inputs, adds a new overflow check or recursively calls itself. A future general summary must model which input path each output path depends on, the lifetime of returned views, effects that remain mandatory for unused output and possible nontermination.

The [result origin analysis](../compiler/rust/core/src/mir/returns/view_inference.rs) limits synchronous propagation to 512 rounds. A nonrecursive chain of 512 helpers already fails with `E0395` before PURO, even when optimization is disabled. A disposable control build changing only that limit to 1,024 accepts the same input and returns 523,776 in both modes. Resolve acyclic callers after their callees and spend a convergence budget only inside recursive components. Keep the ownership diagnostic whenever the required proof is still missing. A higher global limit merely moves the failure to a deeper chain.

### Project a row by path

The experiment enumerates integer leaves of tuple trees in declaration order, with at most four field selections and 32 leaves. A leaf has a full path and scalar type. For example, `[0, 0]` and `[1, 0]` have different ordinals. The proof enumerates every element loan, demands a terminal scalar copy and collects a mask for one physical owner. For multi-field layouts all leaves have the same integer type of at most 64 bits. Whole-element consumers, unknown calls, observable capacity and unsupported operations reject this plan.

For selected logical ordinal `j`, its physical rank is `popcount(mask & ((1 << j) - 1))`. The prototype evaluates the complete input tuple before extracting fields. Push and set write the same compact layout. Indexed lookup keeps the original bounds check and uses the rank within the checked row. Length, order, partial initialization and the successful prefix after a write are unchanged. By induction on successful updates, each retained scalar equals its logical value. A discarded field may still print or fail during construction. These operations remain in their original order.

LLVM reconstructs the access plan after ABI lowering and checks equality with the proposed layout. This shares code with candidate generation. It can catch stale facts but cannot independently detect a mistaken eligibility rule. An independent checker for field paths, offsets and access sites is a prerequisite for broadening the layout set.

### Release after a proven last copy

The prototype considers up to eight append sites for one fresh byte owner. A successful copy can retire the source only when the existing operation whitelist excludes retaining aliases and a traversal of every following normal and exceptional edge reaches no further access before end of storage. The traversal also requires a reachable suspension. It includes cycles. At most one successful edge receives an early storage end. A failed copy follows its original cleanup. No copy is turned into a borrow and no handler is rescheduled.

The barrier experiment allocates one 1 MiB source per child. A child extracts 32 and 64 bytes, reports readiness and waits. The parent waits for every child before releasing them or cancelling them. With no later use and serial production on one owner, the expected live vector payload at the barrier is `96 × N`, and the peak is `1 MiB + 96 × N`. With a later source read both are `(1 MiB + 96) × N`. A single task has the same peak in both cases. This explains why testing only one request misses a concurrency-dependent benefit.

These arguments assume successful baseline allocation and the current language and runtime contracts. A removed allocation may remove an allocation failure. No result here establishes equivalence of arbitrary resource exhaustion, scheduling progress or timing.

## Architecture for the next implementation

### Facts passed from COLI

Associate facts with the exact [verified graph](../compiler/rust/core/src/mir/verify.rs), as [COLI](../compiler/rust/core/src/mir/coli.rs) already does with ownership evidence. Expose read-only queries for the following facts only when an optimization needs them.

| Query | Conservative answer when uncertain | Example use |
| --- | --- | --- |
| Which owner and paths can this place refer to at this program point? | All reachable aliases | Restrict in-place updates and early release |
| Which paths may an operation read, write, retain or return? | Full access and possible escape | Follow an extracted helper |
| Which paths are read by drop, unwind, equality, identity or weak access? | Preserve original object and cleanup | Split payload while retaining identity |
| When does a loan or external operation finish on each exit? | Through the last possible completion | Retire a buffer after cancellation drains |
| Which tasks can overlap, publish or transfer this owner? | Concurrent and shared | Refuse unsynchronized reuse |

Keep owner identity separate from physical storage. An isolation region, a set of potentially aliased values, is distinct from a memory arena, a set of allocations freed together. Task isolation alone never proves a common destruction point. Revalidate transformed MIR and discard stale facts after a body, call contract, layout or control-flow change.

### General field and call summaries

Represent demand by an interned tree of field, variant and element paths. Start with a sparse set of watched leaves. Collapse an unknown subtree to full demand without forcing unrelated siblings. Retain the current bit mask for small flat aggregates. For recursive types, summarize a repeated path with a conservative suffix and never expand an unbounded type tree.

A function summary maps requested return paths to required parameter paths and carries separate mandatory reads, writes, fault and cleanup ordering, escape and suspension facts. Keep call-site argument mappings separate from function summaries. A closed helper called by two clients can receive a compact internal specialization and a complete entry for another use. Charge conversions and shared production once. Opaque foreign calls keep the original ABI. Unknown indirect targets require a complete conservative contract.

Compute summaries over strongly connected components of the call graph. Propagate monotone may-facts to a fixed point. Establish must-facts such as uniqueness independently on every path. A cycle or budget limit cannot be evidence of purity, termination or uniqueness. Widen unfinished summaries to conservative behavior. Start with one shared implementation and at most one specialized internal variant per hot function, then measure build time and code growth. Cache by body, dependency summaries, compiler version, target ABI, overflow mode and relevant compiler options.

| Data family | First useful physical choice | Required boundary |
| --- | --- | --- |
| Plain products and nested records | Scalar leaves, compact row or grouped columns | Compute offsets from the target layout, preserve evaluation order and rebuild full values at exposed boundaries |
| Tagged sums and optionals | Separate tag and active payload fields | Preserve discriminant, invalid-tag behavior and cleanup of the active alternative only |
| Classes, inheritance, weak identity | Keep an identity-bearing header and split only proven private payload | Preserve dynamic dispatch, complete-object identity, weak invalidation and exactly-once drop |
| Maps and indexes | Keep the original key, hash and probe structure while narrowing payload | Preserve key equality, iteration order, replacement, rehash and invalidation contracts |
| Immutable trees | Consider packed subtrees or index-based children after construction | Require closed traversal and no observable node identity or external references |
| Cyclic and mutable graphs | Keep identity and ownership topology, first optimize scalar payload reads | No duplication of shared nodes or assumption that a cycle is a tree |

The last five rows are design proposals. This patch changes storage for integer tuples only. The plain-class probe compiles without a layout change. The managed-class probe passes type checking but LLVM still rejects a vector requiring per-element cleanup. That backend gap blocks a safe general class-vector implementation.

### Concurrency and placement

Build on MIR spawn, suspension, join, cancellation and completion edges. Track the owner before and after each edge. Use a partial order of events. Two buffers can share a slot only when release of one precedes the first write of the other on every permitted execution, or when mutual exclusion is separately proven. A dropped handle requests cancellation. Reuse must wait for actual cleanup and the terminal completion of any operation that retains storage.

| Proven access pattern | Candidate | Reason to retain the current runtime path |
| --- | --- | --- |
| Only one task can reach the cell | Direct local slot | Escaped handle, reentrancy or observable retry behavior |
| One writer transfers ownership to a child | Move the descriptor once | A parent alias remains live, publication order is unknown or cancellation can double-drop |
| Immutable data shared by bounded children | Borrow from a stable parent until all descendants drain | Parent may return early or outstanding I/O can outlive the region |
| Independent partial reductions | Local accumulators with an ordered merge | Intermediate reads, non-associative math, observable overflow or cancellation differences |
| Contended state | Existing atomic or record lock | Any unproven replacement of linearization, memory order or snapshot semantics |

Keep spawn and worker migration separate from direct child-frame reuse. Evaluate scheduler fusion and batching only after the compiler can account for fairness, cancellation latency and the original publication order. The measured tasks use a shared gate on the native continuation runtime. This is evidence for task-local storage lifetime, with no change to synchronization or worker scheduling.

### Selection across multiple owners

Use the original verified plan as a candidate for each region. Generate a small set of alternatives per consumer. A materialized result can feed several consumers. A streamed result requires either compatible consumers or a legal reconstruction. A plan that recomputes an effect, changes fault order or extends a borrow across an invalidation point is illegal regardless of cost.

1. Derive lower and upper bounds on length, per-element stride, capacity and simultaneous live owners. Record units separately for heap bytes, stack bytes per activation, continuation storage, work and code growth. Model a buffer's backing allocation once even if multiple views require it.
2. Before ranking, reject layouts that violate ownership, a target ABI, a stack or frame limit, synchronization, unwind, an operation's completion contract or an observable capacity. Include conversion, promotion and cleanup paths in the certificate.
3. For each phase, sum the sizes of distinct live storage blocks. The maximum over feasible phases estimates the peak. Treat concurrent phases as potentially overlapping unless proven ordered. A view can be free to construct while pinning an entire block. Sum of requested allocation sizes, peak live payload and OS peak RSS are three different quantities.
4. Keep a small Pareto frontier of estimated time, peak live bytes and code size for each region and input layout. A plan dominates another only when it is no worse on all modeled dimensions and better on at least one. Compare chains by dynamic programming. For a shared producer, account for every crossing conversion once per actual use. Cut the search at unknown aliases, external calls and unsolved cycles. Use the existing grouped search only for choices shown to be independent.
5. For uncertain data sizes or a trade-off between time and memory, prefer the existing plan. Try a guarded alternative only if the guard uses an already available fact before any irreversible effect. Profiles may guide ranking. They cannot establish alias freedom, bounds, ordering or termination. Keep deterministic tie-breaking and a fixed analysis budget.
6. Verify the proposed graph and each lowering certificate. Preserve a reason for rejection and retry the original implementation. In tests, compare a small connected search against exhaustive valid combinations and check the ranking against actual runs. Cost optimality inside a restricted model does not imply machine optimality.

An exact reservation is a useful candidate when an induction proof establishes exactly one push per iteration, the count is available before construction, no capacity or allocation event is observable and overflow is checked. An upper bound alone may overallocate when a filter discards most input. In the lookup experiment, explicit reservation reduces the number of growth requests without changing the final logical payload. This suggests adding a capacity proof before attempting learned ranking.

The [filter control](../performance/results/2026-12-16/puro-study/README.md#unknown-output-count) exposes why the proof matters. When 4,096 of 524,288 rows pass, reserving for the full input requests 8 MiB against 64 KiB with geometric growth. The process touches few pages in both cases. When 327,680 rows pass, recounting before construction reduces requested capacity from 8 to 5 MiB and adds 9.5% to the median execution time. A second traversal also requires proof that replay is effect-free, deterministic and safe on the same input. Prefer a count already implied by a loop or carried by the producer.

Arenas are appropriate for groups with one proven release frontier and compatible cleanup order. A long-lived outlier can retain the whole arena. Do not copy all packets into a common request arena by default. In the [earlier live Todo run](../performance/results/2026-12-16/puro-backend/live/README.md), a bounded test buffer control lost throughput at 1,024 clients despite helping the in-memory service. This study did not repeat that network experiment.

## Research basis

| Primary source | Transfer to Clust | Limit |
| --- | --- | --- |
| [GCC IPA-SRA, source and design notes](https://gnu.googlesource.com/gcc/%2B/8264fc847f3ebd70cfd743cf81614479ea96d238/gcc/ipa-sra.cc) and [LLVM Attributor](https://llvm.org/doxygen/Attributor_8h_source.html) | Separate per-function facts from call-edge mappings. Track which analyses depend on which results and iterate to stability. | A scalar access summary alone cannot prove the ordering of checked faults or asynchronous cleanup. |
| [Stadler, Würthinger and Mössenböck, Partial Escape Analysis and Scalar Replacement for Java](https://www.ssw.uni-linz.ac.at/Research/Papers/Stadler14/Stadler2014-CGO-PEA.pdf) | Keep objects virtual on paths that use only fields. Materialize before the first genuine escape. | The Java JIT uses machinery unavailable to an ahead-of-time Clust binary. Every escape edge needs a static reconstruction or a pre-effect guard. |
| [Futhark value representation](https://www.futhark-lang.org/blog/2021-08-02-value-representation.html) and [Gibbon](https://gibbon-compiler.github.io/) | Compare field arrays, compact rows and packed trees using actual access patterns. | Futhark's regular arrays and Gibbon's tree traversals have stronger restrictions than arbitrary mutable graphs. |
| [MLIR One-Shot Bufferize](https://mlir.llvm.org/docs/Bufferization/) and [ownership-based deallocation](https://mlir.llvm.org/docs/OwnershipBasedBufferDeallocation/) | Analyze aliasing and read-after-write conflicts before choosing reuse, then reason separately about who must free each buffer. | A vector can grow, a read may fail and a foreign operation may retain a loan after return. |
| [OpenXLA scheduling and buffer assignment](https://openxla.org/xla/hlo_to_thunks) | Model overlapping lifetimes and distinguish logical values from physical storage. | Clust must account for unbounded loops, exceptions and partially ordered tasks on top of static intervals. |
| [Swift SE-0414](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0414-region-based-isolation.md) and [Tapir](https://c.wsmoses.com/papers/cpc16.pdf) | Track reachable aliases across isolation domains and represent spawning and synchronization explicitly. | Proving a transfer safe does not establish that it is faster. Logical concurrency must survive the rewrite. |
| [LLVM coroutine allocation elision](https://llvm.org/docs/Coroutines.html#avoiding-heap-allocations) and [Perceus](https://www.microsoft.com/en-us/research/publication/perceus-garbage-free-reference-counting-with-reuse-2/) | Reuse caller storage for nested lifetimes and consider in-place updates when uniqueness can be established. | Clust has its own continuation ABI and ownership contracts. Neither a reference-counted runtime nor a new source annotation is necessary for the tested cases. |

## What would justify adoption

Start with transparent forwarding because it can reuse an existing proof without changing the calling convention. Follow with the last-copy change after auditing the operation whitelist, including unpublished aliases, failure paths and pending I/O. Review compact rows separately with an independent offset verifier, randomized nested shapes and a measured specialization cap. The reusable long-term interface is a proof about a value and its uses. A pass should not infer safety from a function name, a timing profile or a neural score.

Keep the [existing build budget](native-compiler-checkpoints.md#build-time-and-code-size-budget). Require unchanged diagnostics and cleanup traces, all targeted negative cases, application-level tests, cross-platform measurements, edited builds and large project scaling before promoting the patch. Publish failures against handwritten Rust alongside wins. Measured non-regression can be established for a defined benchmark population and machine. A guarantee for every input, scheduler and architecture does not follow from these experiments.
