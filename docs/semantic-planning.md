# Semantic planning in native Clust

Native Clust uses **A8.4** by default for application emission. LIRA, SEAL and ARCO work with COLI and PURO. Use `CLUST_SEMANTIC=off` for the preceding PURO pipeline or `--coli-only` for baseline LLVM. The [CLI](cli.md#semantic-planning) also exposes earlier stages for comparison.

[Specification](../SPEC.md) · [Language transition](language-transition.md) · [Plan and status](native-compiler-checkpoints.md#semantic-planning) · [Measurement protocol](../performance/universality/README.md#semantic-planning)

This design asks which computation a region must perform and which algorithms implement that computation. A type describes possible values. The code, library contracts and consumers determine what is observable. For example, all five [study functions](../performance/universality/kernels.cl) have the same input and result types. Their obligations range from counting records to preserving breadth-first discovery order.

## LIRA, SEAL and ARCO

| Component | Question | Contract |
| --- | --- | --- |
| [LIRA](../compiler/src/semantic/lira.cl) · Logical Intermediate Representation and Analysis | What result does the program compute? | Extract candidate operations, bounds and recurrences from typed, pruned MIR. The model stores compact sets of candidate families per function. It never authorizes a rewrite. |
| [COLI](../compiler/src/coli/validation.cl) | Is the source program valid? | Check the original graph and infer ownership, writes, lifetimes and suspension. A rejected program cannot publish a plan. |
| [SEAL](../compiler/src/semantic/seal.cl) · Safety and Equivalence Analysis Layer | Which candidates remain legal? | Reconcile proposals with final contracts. The individual proofs bind the actual operands again and check layout, alias, range, ordering and fault obligations before replacement. |
| [ARCO](../compiler/src/semantic/arco.cl) · Algorithm and Representation Cost Optimizer | Which of the proved implementations should run? | Rank a bounded set of schedules under target and cost constraints. A cost estimate cannot discharge a safety condition. |
| [PURO](../compiler/src/puro/puro.cl) and [LLVM emission](../compiler/src/llvm/ir_emit.cl) | How is the selected computation implemented? | Supply physical demand, storage, ABI and layout facts, verify the plan, then lower the selected operations. Keep verified execution on a failed proof or guard. |

The interfaces describe responsibilities. PURO supplies some facts before final selection and also consumes the selected plans. ARCO currently ranks specific alternatives, such as a portable weighted fold versus ARM64 dot-product tiles. It has no authority to synthesize arbitrary algorithms. The S, U and V selectors remain reproducible controls. See the [A checkpoints](native-compiler-checkpoints.md#lira-seal-and-arco) and [measured results](../performance/results/2026-12-27/architecture/README.md).

## Boundaries

```mermaid
flowchart TD
    A["Typed bodies and declared contracts"] --> B["Lower, validate structure and prune MIR"]
    B --> C["LIRA proposes computations"]
    B --> D["COLI checks the original graph"]
    D -->|Rejected| E["Source diagnostics"]
    D -->|Accepted| F["Rebuild result views and compute demand"]
    C --> G["SEAL reconciles contracts"]
    F --> G
    F --> H["Verified fallback"]
    G --> I["Bind operands and prove each physical plan"]
    I -->|Proved| J["ARCO selects a legal schedule"]
    I -->|Unknown| H
    J -->|Guard fails| H
    J -->|Guard holds| K["LLVM"]
    H --> K
```

A8.4 and earlier U, V, A and F stages run discovery immediately before COLI infers returns, writes, storage and loans. LIRA uses typed, structurally valid MIR. Parsing, type checking and reachability pruning still precede discovery. The original source has to pass COLI even when a proposed algorithm would eliminate the offending access. S0–S6 retain the earlier path that starts after COLI. With `CLUST_SEMANTIC=off` the compiler skips semantic discovery and retains PURO physical planning.

## What a region means

- Inputs and outputs include values, state before and after the region, result types and demand. Preserve identity, aliases and escapes where observable. A versioned mathematical sequence is useful only while the needed elements remain stable.
- Retain the original PC for each operation. Branches, success and unwind edges, source spans, cleanup and callee identities remain available from the graph. Model the first fault, order and multiplicity of effects, termination, suspension and cancellation. Treat an unresolved call as a barrier.
- Identify cycles on the normal CFG. A cycle suggests an induction proof. Establish an initial state, a guard, a transition, preservation of every other live value and the exit result. An operation count or a matching function name cannot establish this proof.
- Search a bounded family of implementations. Charge for memory traffic, synchronization, branches, conversions, live bytes, guard overhead and code growth. Resolve ties deterministically. Keep the existing verified path for failed static checks and run-time guards. Never replay a completed effect.

The [region index](../compiler/src/semantic/semantic.cl) streams one function at a time. The 2,048-block and 2,048-local limits bound the extra index. It records normal DFS back edges, exits, indexed reads, writes, call boundaries and obligations tied to the existing backward demand analysis. Counts describe local operations, including temporary writes. They cannot establish transitive purity or termination.

## Worked example

A fresh byte column evolves by `x' = (x + v) & 255`. If velocity is invariant, each component is independent and only the final state is observed, induction yields `x(t) = (x(0) + t*v) mod 256`. For a final weighted sum, a block starting at zero-based index b contributes

```text
(b + 1) * sum(y[k]) + sum(k * y[k])
```

Here y is the final byte. A block of at most 256 items has local weights in 0 through 255. Its two sums are bounded by 65,280 and 8,323,200. Proving every prefix of the full reduction also fits requires a separate bound, for example n ≤ 2²⁸ for an unsigned 64-bit total. Bounds on memory accesses, the initial copy, allocation failure and cleanup have their own obligations. An intermediate observer, interaction between entities or an unknown call breaks the proof.

## Other useful specifications

| Specification | Alternative | Reason to retain the original |
| --- | --- | --- |
| Count records with at least one match | Search for a literal first and skip the matched record | A delimiter in the literal, per-record validation or effects on skipped records |
| Sum selected frame bytes | Widen independent groups and reduce once | A partial frame, unproved range or observable intermediate overflow |
| Process a finite key domain | Use a dense table for small proven domains | Unknown keys, externally visible capacity or allocation failure |
| Repeated aggregate query | Maintain an aggregate at each update | An alias, external update, failure or observer outside the maintained invariant |
| Ordered reachability | Use a compact FIFO and packed fields | Changed discovery order or unvalidated input |

Start with local rules whose preconditions can be checked independently. A later search over equivalent expressions can share pure terms, while ordered effects retain explicit dependencies. Profile information may choose among proven implementations. It cannot supply a missing proof.

## From a handwritten loop to an automatic decision

A low-level implementation starts with the required result. For a table, the previous element may be part of the output even when the new value immediately replaces it. For a simulation, a final checksum may be the only state that escapes. For a log query, returning matching lines would forbid optimizations that only compute a count. Work backwards from those differences, then choose a recurrence or search order, then decide how to load data and reduce lanes. Inspect generated machine code and compare the same algorithms before attributing a speedup to instruction selection.

The S series makes two passes over different representations. [S0](../compiler/src/semantic/semantic.cl) consumes the checked pre-ABI graph and PURO demand. The small per-function tag only determines which expensive proof to attempt. [Physical emission](../compiler/src/llvm/ir_emit.cl) checks the selected function after layout and calling convention decisions. The [bounded CFG cursor](../compiler/src/semantic/semantic_match.cl) follows operands from definitions through each observed use. Unknown operations, unsupported projections, mismatched successors or fuel exhaustion reject the match. The existing checked implementation remains available. The [ABI rejection path](../compiler/src/llvm/ir_abi.cl) clears logical tags as well as storage decisions.

| Candidate | Required evidence | Implementation boundary |
| --- | --- | --- |
| [Independent updates](../compiler/src/semantic/semantic_fold.cl) | One immutable input and a copied column, exact loop nests and mask, constant trip count from 0 to 255, no intermediate observer | Redirect one preheader after the copy. Retain the checked loop for lengths above 2²⁸. Use the original cleanup on both paths. |
| [Record count](../compiler/src/semantic/semantic_records.cl) | Verified byte search, borrowed range, entire literal predicate and outer count. The literal is 1–64 bytes, starts with the searched byte and contains no delimiter. | Search possible starts with `memchr`, then compare with `memcmp`. Advance one byte after a miss. Skip to the next delimiter only after a hit. Guard lengths above the signed 64-bit range. |
| [Byte sum](../compiler/src/semantic/semantic_simd.cl) | The checked PURO T1 and T3 proof covers all prefixes and the entire immutable input. | On ARM64, mask overlapping lanes of the last in-bounds vector. Inputs below 16 bytes use scalar loads. |
| [Dense byte table](../compiler/src/semantic/semantic_dense.cl) | Closed uses of a fresh owner, one dominating successful zero fill of at most 65,536 bytes, copied reads, at most 32 known call sites. Prove a strict upper bound for each index. | Preserve construction, capacity, initialization and destruction. Replace individual proven reads and writes with direct access. This rule currently requires a dense input representation. |
| [Maintained sum](../compiler/src/semantic/semantic_incremental.cl) | The same table proof plus an exact read-only observer summing all bytes into a zero-initialized unsigned 64-bit accumulator. | Reset the auxiliary total for each lifetime. Replace each update with `total - old + new` and the byte store. The old byte is at most the total. The new total is at most 65,536 × 255. No additional call may intervene. |
| [Weighted schedule](../compiler/src/semantic/arco.cl) | A proved independent update and a supported native target. | Compare the portable 16-lane implementation and four dot-product block sizes. The cost proxy counts horizontal reductions per full 256-byte tile. The largest legal block needs two reductions. Other targets keep the portable version. |

The schedule comparison is deterministic and deliberately small. It has no model for the distribution of record lengths, candidate frequency, neighboring functions or code placement. The checked loop is the reference semantics. The equivalence arguments are implemented as conservative recognition rules with tests. An independent translation validator for arbitrary generated loops remains future work.

## Conditional analysis before COLI

[Validation](../compiler/src/coli/validation.cl) hands all pruned graphs to [discovery](../compiler/src/semantic/lira.cl) before any inferred contract is available. Discovery has no authority to alter MIR. It indexes normal edges, operations and obligations without PURO demand. A name from the compiler's built-in vector or byte library can suggest a contract provisionally. A user function name, project name, local number or benchmark input cannot select an algorithm.

The lasting summary costs one byte per function, plus array storage. Bit values in `SEM U0` output are additive. Temporary state for the proof is discarded at each function.

| Bit | Meaning | Remaining evidence |
| ---: | --- | --- |
| 1 | Copy and independent update candidate | Private copy, source range, recurrence and final observation |
| 2 | Record predicate or counter candidate | Literal, delimiter, exact predicate and record consumption |
| 4 | Indexed table candidate | Dominating fill, closed aliases, bounded keys, permitted writes and queries |
| 8 | Byte reduction candidate | Complete range, immutable bytes, result and prefix bounds |
| 16 | Symbolic byte sum | Stable parameter, trusted reads, zero seeds and physical slots |
| 32 | Symbolic update and weighted observation | Trusted copy, disjoint slices, no other observers and checked bounds |
| 64 | Forwarded predicate candidate | Verified helpers and terminal predicate |
| 128 | Forwarded sum candidate | Verified helpers, terminal sum and table invariant |

After COLI, [PURO](../compiler/src/puro/puro.cl) rebuilds graphs when return views require it. It rejects conditional summaries with suspension effects, result origins, result components, write origins or write components. It intersects proposals with a new analysis of the final graph, using actual return views. For calls, every intervening function must survive this check. [Emission](../compiler/src/llvm/ir_emit.cl) binds the physical operands again, verifies the full consumer and keeps the original fault and cleanup paths. A missing proof leaves verified code in place. No provisional operand is a physical address or a permission to omit a check.

### Reasoning about values

[Symbolic evaluation](../compiler/src/semantic/semantic_values.cl) follows a bounded path and gives each local a mathematical meaning at the current point. A move can carry that meaning to a new slot. Assignment replaces it and a storage end kills it. Unmodelled calls, projections, operations and control edges stop the proof. Only the explicitly supported commutative operations exchange operands. No general reassociation of checked arithmetic is assumed.

For a sum, the initial index and total are zero. At the header, `i` names the first unconsumed byte and `total` is the sum of the preceding bytes. Both `i < n` and `n > i` identify the true successor. It must restore `i + 1` and `total + widen(input[i])` on the back edge while preserving the other incoming values. The false successor must return the incoming total. The length may have been saved before the loop. The existing checked PURO guard requires the full sum to fit. A skipped byte, an extra assertion or a different result prevents the transformation.

The [recurrence proof](../compiler/src/semantic/semantic_fold.cl) uses the same interpreter for two other transitions. The first takes independent old and velocity bytes, widens both, adds, masks by 255, narrows and writes the same position once. The second observes the one-based weighted sum. Either operand may be materialized first. The proof still requires the copy, the fixed outer loop and a closed observer. Only the inner transitions use this general value model. The outer skeleton and the record parser still have structural checks.

### Composing observations

[Helper analysis](../compiler/src/semantic/semantic_helpers.cl) follows at most four direct functions that each reborrow one entire read-only byte array, call a single callee and return its exact scalar result. A cycle, extra read, conversion, assertion, mutable parameter or fifth link stops composition. A boolean path can lead to the verified literal predicate in a record counter. A sum path can justify maintaining a private table aggregate across overwrites. Each physical consumer must prove the terminal body, including guards, before skipping calls.

The [equivalent programs](../performance/universality/equivalent.cl) change loop and call structure while preserving the public contracts. The [measurements](../performance/results/2026-12-26/universal/README.md) separate recovering existing schedules on those programs from improving an already recognized algorithm. The U stages cover a finite set of byte operations. The V stages below separate the proof of a valid address from the interpretation of a value.

## Typed symbolic analysis

Consider two questions about `rows.at(i).amount.units`. Is the element present on every path reaching this point? If the program sums that field, is the checked result equivalent to an unsigned reduction? The first answer depends on the array and the live index. The second also depends on the field layout, element range, recurrence and observable effects. A positive answer to the first question is useful even if the second remains unknown.

[Discovery](../compiler/src/coli/validation.cl) runs on structurally validated and pruned MIR before return, storage, write and loan inference. [The range analysis](../compiler/src/semantic/semantic_bounds.cl) keeps a separate byte per function. Bit 1 proposes read elimination and bit 2 proposes a reduction. No provisional block or slot number crosses the boundary. COLI validates the original graph and reports the same source errors even for a rejected candidate.

[The emitter](../compiler/src/llvm/ir_emit.cl) repeats the proof on the current graph with resolved views, result and write contracts, effects and physical layouts. A function with suspension, borrowed results, return or write origins or components, alternative variants or planned roots cannot use these rewrites. A read also has to match a trusted core operation, the expected read-only loan and its element type. A competing packed-column or region plan excludes that site. In analysis mode no replacement is emitted. Unchecked arithmetic cannot authorize these rewrites.

### V0 and V1. Identity of a read

1. Bind the read-only array descriptor to a parameter through unique reborrows. V1 includes the exact sequence of declared field indices. Two arrays of the same type in sibling fields have different identities. A second dereference, a dynamic projection or an enum downcast stops this proof.
2. Recover the length from the same descriptor or an unmodified snapshot. Bind each index to a read of a named `usize` value. For V0 and V1, follow a linear path to a strict guard such as `i < n` or `n > i`. An assignment, expired slot, mutable loan or unmodelled call invalidates the relevant relation.
3. Return a pointer to the original element using its physical LLVM type. The proof removes only the redundant bounds test. It leaves index evaluation, field selection, element ownership, further checks, cleanup and destruction in the original program. This applies to any native `Array<T>` element whose read meets the conditions, including instantiated records. No arithmetic property of `T` is required.

### V2. Guards on different paths

An access `a.at(i + k)` requires a strict upper bound. With nonnegative literal offsets and checked additions, `i + d < a.len()` suffices for `k <= d`. For `i + d <= a.len()` the requirement is `k < d`. Reversed comparisons and false successors are normalized. For example, the surviving path after `if i + 2 > a.len() { break; }` justifies both `a.at(i)` and `a.at(i + 1)`. The original additions retain their overflow edges.

A reverse worklist starts at the index snapshot. Each incoming path must encounter a sufficient guard before entry, an invalidating operation or an unresolved edge. The query keeps one fixed descriptor and index expression. Revisiting an unchanged cycle closes only that edge. Every edge entering the cycle is still checked. This handles joins, nested loops, non-unit strides, early exits and `continue` without deriving the trip count. A single uncovered arm keeps the check.

Each function is limited to 1,024 blocks, 768 locals and 32 read sites. The analysis bounds loan and snapshot chains at 16 steps, field paths at 16 fields, scalar stability walks at 48 predecessors and the linear search at 96. Unsupported forms keep the verified implementation.

### V3. Value and layout of a reduction

[The interpreter](../compiler/src/semantic/semantic_values.cl) identifies zero seeds, a unit induction variable, a full read-only traversal and exactly one unsigned leaf per iteration. It proves the update `total + widen(leaf)`, preservation of the other incoming values and the exact return of the final `u64`. It accepts at most 512 blocks and 384 locals. The earlier byte-array sum remains on its existing path.

[Physical selection](../compiler/src/semantic/semantic_typed.cl) accepts an unsigned `u16` or `u32` element or a direct `u8`, `u16` or `u32` field, including nested fields. Every projection is rebound to the actual layout. Tagged, tracked, indirect and resource-sensitive cases retain their checked loop. For width `w`, every prefix fits if `n <= floor((2^64 - 1) / (2^w - 1))`. The bound follows from nonnegativity. It does not justify signed or floating-point reassociation.

For a nonempty input satisfying the guard, LLVM computes the stride and field offsets, loads each leaf, zero-extends it and performs a non-wrapping reduction. The loop writes the final index and total before resuming the original header. Empty or oversized inputs enter the checked path. They retain any independently proved read eliminations. No fast path removes an intermediate observer or changes an allocation.

[Executable examples](../performance/universality/observations.cl) exercise these rules. See the [stage record](native-compiler-checkpoints.md#typed-symbolic-analysis) and the [paired measurements](../performance/results/2026-12-26/symbolic/README.md) for coverage, counterexamples and the cost of the different schedules.

## Implementation of the A stages

### A0. The evidence boundary

[LIRA](../compiler/src/semantic/lira.cl) owns the model in `Checked`. It stores two compact sets of proposals per function. It never keeps early block numbers, addresses or slot identities in that model. A failed check cannot publish it. [SEAL](../compiler/src/semantic/seal.cl) intersects the logical proposals with the post-COLI graph, checks the final result and write contracts, and rejects mismatched inventories. Read and reduction candidates require a fresh structural proof at emission. An ABI rejection clears both sets before retrying. [ARCO](../compiler/src/semantic/arco.cl) ranks the eligible weighted schedules. The [LLVM templates](../compiler/src/semantic/semantic_schedule.cl) consume its decision.

With explanations enabled the A stages report candidate counts under `LIRA`, confirmed logical functions under `SEAL` and selected schedules under `ARCO`. The two LIRA counts can overlap. A retained function can still fail a later operand, ABI or layout check. The existing `SEM` lines remain available for the individual rules.

### A1. Two live indices

In `window` in [planning.cl](../performance/universality/planning.cl), the guard `i + base + 2 <= input.len()` protects both `base + i` and `1 + (i + base)`. LIRA binds an unordered pair of distinct named `usize` slots and at most one literal offset. A guard over different slots cannot protect the read. The equality is between successful mathematical results. The actual checked additions remain in program order.

[Range verification](../compiler/src/semantic/semantic_bounds.cl) first proves that the two captures are on a linear path, then checks stability from the earlier capture through the consumer. Its reverse search requires both values to remain live and unchanged on every incoming path. The earlier guard must observe that same pair and the same descriptor. An uncovered arm, an assignment to either slot, an expired value or a guard that can include the first out-of-bounds offset prevents elimination. This rule does not infer a relation between independently evolving counts.

### A2. Private writes

An input read and a write to a different array can share a loop. The proof starts with immutable parameters. SEAL uses the [definition and use graph](../compiler/src/puro/puro_graph.cl) to identify fresh integer arrays, check construction and unique moves, and follow each loan to a single receiver call. Allowed operations are trusted length, copied reads, reserve, push, indexed replacement and zero fill. Every mutable loan must be covered. An unknown helper using that loan, a mutable parameter, an indirect owner, a leaked element loan or an unmodelled write stops the proof.

The exemption is local to the verified call sites of the current graph. The bounds walk can cross those calls while the indices and read-only input remain stable. It cannot remove a write, skip an allocation or cross an exceptional successor. The search considers at most eight candidate allocations, 32 mutable loans in the function and 32 receiver sites per owner. The [KV example](../performance/universality/kernels.cl) has four reads of a guarded input record and a separate mutable table. The table still uses its own S4 proof.

### A3. Cost and legality of an accumulator

SEAL derives the maximum safe length from the unsigned leaf width and accumulator width. For `u16` the largest word is 65,535 and `65,537 × 65,535 = 2^32 − 1`. Every prefix is nonnegative and bounded by the full sum. Narrowing is legal up to that length. The result is zero-extended to the original `u64`.

For contiguous words on ARM64, ARCO estimates four 64-bit vector additions or two 32-bit vector additions per eight words. It charges three extra operations for the guard and final extension. Two full vectors are the first point at which the estimated savings exceed the charge. The [emitter](../compiler/src/semantic/semantic_typed.cl) selects the narrow loop for 16 through 65,537 words. Shorter and longer nonempty inputs retain the V3 wide schedule within its own safe range. Empty and oversized inputs follow the verified source loop. A projected field, other leaf width or unsupported target keeps the wide plan. LLVM still chooses the instructions. The [size study](../performance/results/2026-12-27/architecture/README.md#the-arco-choice-on-contiguous-words) shows the cost of this heuristic. Even the wide path can pay for the extra dispatch on short inputs.

### A4. Related lengths and strides

A4 follows F3 in the selector order. All service choices remain available. The [index model](../compiler/src/semantic/lira.cl) can describe `a*i + b*j + k` using at most two distinct live unsigned indices, positive constant scales and an optional constant offset. The order of the terms can differ in the guard and the read. The model binds each scale to its own capture. It does not distribute multiplication over addition. The original multiplications and additions keep their overflow checks and evaluation order.

Consider the two reads in [paired](../performance/universality/relations.cl). The successful path through the initial test proves `left.len() + 1 <= right.len()`. In the loop, `offset + 2*i < left.len()` protects both `left[2*i + offset]` and `right[offset + (2*i + 1)]`. The latter needs exactly one extra element. Reversing the length test, removing the extra element, changing the stride or advancing the index before the second read loses that proof. The first read remains eligible.

The [reverse walk](../compiler/src/semantic/semantic_bounds.cl) requires a sufficient length relation on every incoming path. It normalizes both outcomes of comparisons. Equality works in either direction and strict inequality supplies one extra element. A cycle cannot create a relation by itself. A path to entry without evidence, a conflicting descriptor, an exceptional edge or exhaustion of the 256-block relation budget keeps the ordinary checked access. The proof concerns the two bound descriptors. It grants no permission to combine their storage.

### A5. Effects of direct helpers

The [helper analysis](../compiler/src/semantic/seal_calls.cl) distinguishes a closed scalar function, a reader of integer vectors and a writer through its first parameter. It examines up to eight parameters and 128 blocks per helper. Each of five rounds reads the preceding round's results. Unresolved recursion, unknown imports, suspension, indirect dispatch, returned views and unmodelled writes stay opaque. When an ABI graph exists the two summaries must agree.

The caller then rebinds each actual argument. A write requires a fresh private integer array or a distinct direct field of a single exclusive aggregate. The latter requires a unique root, direct field projections and a single writer call per mutable field loan. Any overlap between read and written field sets rejects the proof. [The example](../performance/universality/effects.cl) covers a private scratch buffer, an update to a sibling field through two helpers and a read through a separate function. The `SEAL A5` count is the number of classified sites in the function. Count `SEM V0` lines to identify the reads that actually passed.

The exemption is local to the checked normal continuation of each call. Every helper still executes in its original position. A helper can fail during checked arithmetic or allocation. Its unwind path and cleanup remain intact. COLI validates the source and establishes the ownership contracts before SEAL can use an exemption.

### A6. Reduction and storage costs

For a contiguous unsigned 16-bit sum on ARM64, [ARCO](../compiler/src/semantic/arco.cl) adds three units for the second loop's instruction footprint to A3's three units of dispatch and extension. Saving two operations per eight words must pay for both. The first profitable length for emitting both loops in this model is 32. Once the second loop exists, its code size is already paid for. Dynamic dispatch charges only the three execution units and starts at 16. The SEAL upper bound stays at 65,537. One wrapping subtraction and unsigned comparison implement the inclusive runtime interval in LLVM. This wrapping operation only implements dispatch. Source arithmetic retains its original checks.

If every visible direct caller builds a fresh short vector with a bounded number of pushes, the emitter can omit the alternate loop entirely. The search stops at eight calls or 32,768 inspected blocks. The hint can only suppress an optimization. Unknown input length retains dynamic dispatch. Unsupported targets, projected fields and other element widths keep the previous wide schedule.

[Private work lists](../compiler/src/semantic/frontier.cl) have a separate decision. LIRA looks for construction, push, indexed read and a backedge. SEAL rechecks a fresh, closed `Array<usize>` with a reserve and a length observation. Each pushed value must fit in 32 bits by construction, including literals, unsigned extensions or a verified two- or four-byte decoder. Every read must feed a single immediate copy. Escaping descriptors, mutable element reads, replacements, unproved inputs and overlapping physical specializations block the change. The search examines at most four allocations and accepts at most one owner per function.

ARCO limits the number of specialized push and read sites to eight and declines a known small reserve. The [collection emitter](../compiler/src/llvm/ir_collections.cl) writes four contiguous bytes per element and widens the checked read immediately. Capacity remains in logical elements. Reserve and growth still request eight bytes per element from the allocator. This reduces the touched payload and leaves requested bytes, allocation failure points, FIFO order and the external ABI intact. There is no claim of a twofold reduction in RSS.

See the [A4–A6 measurements](../performance/results/2026-12-27/advance/README.md) for the application comparisons, boundary probes, visit traces and injected allocation failures.

### A7. Release review

`CLUST_SEMANTIC=a7` keeps the A4 index relations and A5 helper proofs, including all of their rejection paths. It also inherits the F3 service pricing. Two ARCO choices differ from A6 on ARM64.

* **Work-list storage.** A7 keeps the original eight-byte index. The A6 representation slowed all five additional graph shapes despite a shorter instruction listing. It also retained the original allocation size. With explanation disabled, A7 skips the work-list search. With explanation enabled, SEAL can still describe a legal candidate and ARCO reports `rejected=index32 reason=measured-regression`. Both paths must emit identical IR. The A6 selector remains available for comparisons.
* **Word sums.** A7 emits the two bounds of the original guard. A proven contiguous sum can use the narrow accumulator at 16 through 65,537 words inclusive. A7 omits that alternative only when the bounded caller search finds exclusively shorter inputs. This retains the dynamic choice at 16 through 31 words, which A6 could suppress for known callers. Uncertain lengths keep both paths. The original source checks and the SEAL upper bound still apply.

The [review](../performance/results/2026-12-28/review/README.md) separates whole-application comparisons from isolated changes. Compare A7 to A6 for the representation decision, to A5 for the cost of retaining the wide layout, and to the former PURO default for the entire pipeline. A rule can be safe and still lose throughput. The application selector leaves the compiler bootstrap configuration unchanged.

### A8. Independent computation fragments

Set `CLUST_SEMANTIC=a8` to try A8.1. A7 recognizes a weighted byte fold or record count when the function immediately returns its result. Adding `return count + 1;` makes the final addition part of the observable behavior, but leaves the scan unchanged. A8.1 can select that scan and return to the original MIR at the first block after it. The checked addition, any later branches and their failure paths still execute there. The native PURO default and earlier selectors keep their previous policies.

1. **Find the boundaries.** The pre-COLI model retains candidate families. The [LIRA walk](../compiler/src/semantic/lira.cl) constructs a temporary set of blocks and definitions between a matched preheader and a continuation in the current graph. It follows normal successors and both sides of branches. No block or local identifier survives a graph rebuild. The scan and fold matchers can step over up to 64 blocks of simple scalar setup before their seeds or length calculation. Setup still runs on both paths.
2. **Check the exit state.** [SEAL](../compiler/src/semantic/seal.cl) checks all predecessors of the proposed region. The only allowed external edge enters from the preheader. The original continuation must never reenter it. The use graph includes operands and projected places. SEAL walks the continuation including unwind successors and rejects any observation of a skipped definition unless the selected schedule restores it. It also checks the separately allocated byte column because the fused fold leaves the original bytes in that storage. Cleanup remains in the source graph. The original family proof still validates the loop body, operations and failure guards.
3. **Choose and rejoin.** [ARCO](../compiler/src/semantic/arco.cl) reuses the established target schedules and bounds. A failed runtime guard enters the original loop. A failed proof leaves this specialization disabled. No arithmetic from the consumer moves before the loop. Enabling explanations prints the two block numbers, the checked boundary and the schedule decision.

| Family | State restored on success | Rejection example |
| --- | --- | --- |
| [Weighted byte fold](../compiler/src/semantic/semantic_fold.cl) | The weighted total. Allocation and the initial copy still execute. | Any later branch reads the private column or a skipped loop counter. |
| [Delimited record count](../compiler/src/semantic/semantic_records.cl) | The number of matching records. | The caller also needs the final scan offset, or a match increments the count by two. |
| [Typed unsigned sum](../compiler/src/semantic/semantic_typed.cl) | Both total and terminal index. The original header runs again before the consumer. | A second element access or an unverified projection breaks the induction proof. |

The [typed example](../performance/universality/fragments.cl) uses the final index in checked arithmetic. The unsigned byte observer shared with other proofs still requires an exact whole-function result. A8.1 handles one recognized region per function with the existing input and `u64` result contracts. The fragment walk caps a graph at 512 blocks and 384 locals. The [next checkpoint](#a82-internal-entries-and-additional-outputs) covers internal entries. Multiple independent regions and reuse across edits remain [later checkpoints](native-compiler-checkpoints.md#a8--independent-computation-fragments). See the [differential checks and measurements](../performance/results/2026-12-28/fragments/README.md).

### A8.2. Internal entries and additional outputs

`CLUST_SEMANTIC=a8.2` first tries the A8.1 rules. When those fail, it can find a region after a guard, inside a conditional arm, after an earlier loop, or after a merge. The [example](../performance/universality/entries.cl) returns early for a singleton, joins two values of a bias, sums words and uses both the final index and the sum. The entire prefix and the downstream arithmetic remain in their original blocks. The older selector `a8` still means A8.1.

**Discovery.** [LIRA](../compiler/src/semantic/lira.cl) considers candidate initialization sites anywhere in a bounded graph. It uses a direct loan for the copied recurrence and a zero `usize` seed for records and typed sums. For seeded loops it follows the actual receiver into the header. Each family must still prove its seed values, branch predicates, updates and backedges. The new typed path binds the induction pair locally, so an unrelated mutable scalar in the prefix no longer prevents a match. The early model passes only candidate families across COLI.

**Entry proof.** [SEAL](../compiler/src/semantic/seal.cl) walks backwards from the proposed preheader. All paths into it must go through the same complete initialization. A merge before the first seed is legal. A jump into the middle of initialization or an edge into the loop body from outside the chosen entry disqualifies the proposal. Each step in the receiver chain must be an immutable, uniquely defined loan of the correct type. Its definition must dominate the next use. The chain must resolve to the exact parameter descriptor that the schedule will read. A mutable alias, ambiguous reaching definition, unrelated local array or unproved projection prevents selection. The continuation must not reenter the region.

**Output proof.** SEAL inspects normal and exceptional uses of skipped definitions, including projected operands. The original aggregate must be consumed. A second observed local is legal only with a recipe justified by the same proof. A third is possible in the weighted fold. The private byte column remains unobservable except for cleanup.

| Region | Additional values | Why the value is exact |
| --- | --- | --- |
| Weighted fold | Final tick and final fold index, independently or together | The zero-based update loop reaches its literal bound even with no positions. The final fold reaches the proven column length, including zero. |
| Record count | Final scan offset | Empty input leaves zero. A final separator gives the input length. A missing final separator makes the original scan return the length and then increment it. |
| Typed unsigned sum | Final element index | The existing narrow and wide paths store the length and total and recheck the original header. The new entry proof allows unrelated earlier control flow. |

**Emission.** [ARCO](../compiler/src/semantic/arco.cl) reports the selected outputs. Weighted counters are stored only when needed. A [record scan](../compiler/src/semantic/semantic_records.cl) reads the last byte only when the offset is live and the input is nonempty. The existing signed-length guard bounds `length + 1`. Every failed runtime guard still executes the source loop. A failed proof leaves the earlier compilation policy in place.

One selected fragment still requires one immutable array input and a `u64` result. The search examines at most 32 candidate sites per family, 16 input bindings per chain, 512 blocks and 384 locals. Arbitrary placement refers to a proved single-entry region. Joining different seeds, returning the modified private column, reconstructing arbitrary loop state and combining multiple replacements require additional proofs. See the [A8.2 measurements](../performance/results/2026-12-28/entries/README.md).

### A8.3. Composing disjoint regions

`CLUST_SEMANTIC=a8.3` lets one function use several independent schedules. In the [example](../performance/universality/composition.cl) two reductions read the same immutable input. The first result can return early. Both indices and both sums contribute to the final checked expression. An input whose sum is 17 must bypass the second reduction.

**Discovery.** LIRA keeps the existing bounded search over initialization sites for record counts, weighted folds and typed sums. Multiple proved reads can now nominate the typed family before COLI. Every typed candidate must bind its own read in the final physical graph. The presence of another proved read alone cannot justify lowering. A failed candidate leaves its source loop intact and the search can continue.

The [nested-field test](../cli/tests/commands/semantic.rs) sums a row's `u16` code and `u32` unit count in separate loops. SEAL derives a separate prefix bound for each leaf. Reading the key keeps the full row layout. When that read disappears, PURO can pack the two remaining fields. The typed emitter then declines the original-layout schedules and the packed implementation keeps the same result.

**Disjointness.** Each candidate first passes its individual entry, effect, cleanup and output checks. [SEAL](../compiler/src/semantic/seal.cl) then computes the set of normal blocks from the loop header up to the continuation. It includes the preheader and excludes the continuation. It tests the entire set for conflicts before updating the per-function bitmap. Numbering and source order do not establish disjointness. The [validation probe](../compiler/src/probes/validation_test.cl) uses out-of-order block numbers to check a duplicate claim, a partial overlap and adjacency on both sides of the original claim.

**Selection and emission.** [ARCO](../compiler/src/semantic/arco.cl) preserves the existing family priority and keeps the first legal candidate in a conflict. An exclusive whole-function match closes the plan. The [LLVM emitter](../compiler/src/llvm/ir_emit.cl) redirects only accepted preheaders. All original branches, skipped-loop fallbacks, operations between loops and unwind blocks remain in place. The first schedule retains its existing labels. Subsequent schedules use the preheader number to qualify private labels, SSA values and phi edges. The [template formatter](../compiler/src/semantic/semantic_schedule.cl) inserts this prefix at a caret in a trusted template. Original MIR labels, local slots, argument names, types and literals are passed through unchanged.

The preheaders may be sequential or in mutually exclusive arms. An earlier result may control entry to a later region. Composition preserves the original control flow and performs no loop fusion or reordering. The A8.2 input, output and graph limits still apply. A8.4 inherits these rules. See the [measurements](../performance/results/2026-12-28/composition/README.md).

### A8.4. Reusing conditional summaries and pricing code growth

Omit `CLUST_SEMANTIC` or set it to `a8.4`. Two independent decisions affect the result. ARCO prices additional schedules on every A8.4 compilation. LIRA can also reuse the candidate families from an earlier checked, optimized emission when [given a cache directory](cli.md). The cache remains disabled unless explicitly configured.

**What crosses an edit.** Before COLI the [LIRA model](../compiler/src/semantic/lira.cl) can reuse two small masks per function. One lists possible loop families and the other lists candidate bounds checks. No previous block, preheader, local, field address, proof or generated instruction enters the rebuilt graph. A cache hit skips the corresponding discovery scans. The compiler still derives helper forwarding and service proposals, analyzes ownership and actual access modes, and asks SEAL to verify each proposed transformation on the current MIR. ARCO makes a fresh choice. Even a damaged or stale nomination cannot authorize lowering.

**When a summary applies.** The [key](../compiler/src/semantic/semantic_cache.cl) covers the target properties, PURO trial policy, nominal and product layouts, foreign symbols and the ordered bodies reachable by direct calls. For each function it includes types, local roles, literals, normal and exceptional successors, calls and operands. Local identity comes from the MIR slot. Array literals generate names containing source offsets, so local spellings and source locations are excluded. This allows a length-changing edit to one kernel to leave four other keys intact. Changes to a shared helper invalidate its callers. Changes to the layout or foreign symbol tables may conservatively invalidate unrelated functions.

Eligibility requires one immutable array input, a `u64` result, at most 512 blocks and 384 locals. A closure spanning more than 64 functions or 4,096 blocks, an indirect call or a suspension falls back to fresh analysis. The hash and checksum are optimization hints. There is no persisted safety proof.

**Storage.** [Native I/O](../compiler/io.c) reads one bounded `lira-a84-v1.bin` in an existing directory. The file holds an eight-byte checksum and up to 128 ten-byte records, evicting the oldest entries first. An absent, truncated, oversized or damaged snapshot causes fresh discovery. Publication after successful emission uses a temporary file followed by an atomic rename. Concurrent writers can lose cached work. An unavailable directory or failed publication leaves compilation usable. Omit `CLUST_SEMANTIC_CACHE` to avoid reading, fingerprinting and publishing summaries.

**What additional code costs.** [ARCO](../compiler/src/semantic/arco.cl) budgets 1,792 estimated bytes per function beyond the first schedule. A record scan costs 192 bytes, a weighted fold 720, a single-width typed sum 352 and a dual-width sum 704. These are estimates based on earlier object deltas. They do not bound the final machine code. A candidate over budget keeps its original checked loop. A later cheaper candidate may still fit.

For typed sums ARCO first estimates the cost of repeating an inline body at every bound read. When the estimate exceeds the budget, the [typed emitter](../compiler/src/semantic/semantic_typed.cl) creates a private LLVM function within the module. Each additional call costs 64 estimated bytes plus the body cost if the function needs a different implementation. Sharing is local to one source function and requires identical generated bodies, including row stride, field offsets, integer widths and narrowing limits. Each site keeps its own length and overflow guards, checked fallback, output stores and continuation. The program still decides which calls execute and in what order.

The [tests](../cli/tests/commands/semantic.rs) cover shifted source locations, changed helpers, invalid snapshots, six identical sums, distinct nested fields and the case where a rejected loop precedes another affordable call. The [measurements](../performance/results/2026-12-28/reuse/README.md) separate repeated builds, object size, the graph link order and runtime effects.

## Automatic service plans

A byte-oriented function can form one synchronous step of a request/reply service. The observable result includes the order of effects, the point at which a failure happens, and the lifetime of bytes kept after a partial send. A Clust export by itself cannot establish how a foreign scheduler or database works. The F selectors make the decision in two parts.

### Compiler obligations

1. **LIRA** nominates a turn from typed MIR before COLI. It accepts a scalar integer result, scalar inputs and a read-only byte array or local byte scratch. A nomination uses a byte per function and carries no operands across validation. F1 adds a possible integer key.
2. **SEAL** rechecks the shape after COLI and against the physical graph when present. It requires a closed result and writes, synchronous effects and a bounded direct call graph. It follows helpers, visits cycles once and collects foreign calls with their exact scalar types and byte access directions. Unknown dispatch, a call through another export, a suspension or an exhausted budget prevents publication. The limits are 12 parameters, 768 locals and 1,024 blocks at the root, with at most 96 visited functions, 8,192 blocks and 16 distinct imports per closure.
3. **ARCO** can publish a conditional implementation offer in checked, optimizing mode. A scratch-only function needs a host operation. The comments carry the exported signature and required imports. The ordinary LLVM instructions are still valid without a consumer. Read the comments from the freshly emitted module before passing it through LLVM or linking. They are internal compiler output and do not authenticate an arbitrary module.

For example, the [telemetry tests](../cli/tests/commands/semantic.rs) pass a byte slice and a scalar through a helper. The host can read both the transitive callback requirement and the stable argument ordinal.

```llvm
; clust.service.v1 indexed-fused @telemetry(read,i32)->i32 @collect(i32,read)->i32
; clust.points.v1 adaptive-pages @telemetry(read,i32)->i32 2
```

F1 traces by-value `i32` arguments at call sites through up to 16 unique copies. It rejects arithmetic, multiple definitions and mutable aliasing on the path. Only ordinals present in both available graphs survive. Bit 1 in the example means that the second input reaches a call unchanged. The mask alone says nothing about a particular callback, the identity of a foreign store or key density.

### Host obligations

The [binding code](../compiler/service_plan.rs) requires an exact export set requested by the adapter, a matching offer for each entry, finite nonzero buffer sizes, exclusive streams and independent turns. Every imported operation must be allowed with its actual type and direction. The owner promises that these calls finish synchronously, do not invalidate or retain arguments and cannot re-enter or schedule work. Missing contracts keep the original service. Foreign assertions are a trust boundary. They must be reviewed together with the adapter.

F0 binds the [framed owner](../runtime/src/io/readiness/framed.rs) to an implementation of `Service`. It indexes readiness by slot, prepares sends and follows at most two additional immediate transitions per ready stream. A turn visits at most 64 queued entries. A wait, close or queued continuation stops fusion. A pending write owns the encoded bytes and a pipelined suffix returns through the queue.

F1 additionally requires the host to identify the exact export and key ordinal and guarantee private point operations. The table must not expose capacity, allocation events, addresses, iteration or drop order. The reply consumes the observation before the next mutation or suspension. [PointTable](../runtime/service/src/lib.rs) starts with hashed entries and promotes a page of 64 keys on its eighth distinct live key. Promotion moves elements. Replacing a key does not count towards occupancy. The directory and dense slot payload together have a 128 KiB budget per table, excluding the hash map, heap allocations inside values and allocator overhead. Negative keys, high outliers and oversized elements remain hashed. A failed directory reservation keeps the entire table hashed. Empty promoted pages are retained.

The [reference adapter](../performance/todo/async_pg/build.rs) implements these contracts for in-memory test streams. The compiler does not inspect HTTP verbs, field names, fixture symbols or benchmark sizes. The Rust host supplies the frame parser and request semantics, including error handling and the existing scoped response encoder. A separate [binary checksum](../performance/specializations/records.cl) uses the frame owner without a point store. F2 also specializes its input. The original R7 handwritten path remains a separate experiment. See [measurements](../performance/results/2026-12-27/services/README.md) and [remaining work](native-compiler-checkpoints.md#automatic-service-plans).

### F2. Direct byte transfers

A handler can allocate an array, clear it, ask a host to fill it, consume it and copy one or two new arrays back to the same host. The [packet example](../performance/specializations/buffers.cl) copies a payload and appends a terminator. F2 keeps that transformation and removes the redundant trips through the host callbacks. The same analysis applies to an input-only reduction and a two-part response.

**LIRA** nominates a local byte array with a by-value `i64` context on a synchronous turn. **[SEAL](../compiler/src/semantic/seal_buffers.cl)** reconstructs the transfer from the checked MIR and again after physical lowering when present. The analyses must agree on callback identities and output count. The following conditions apply.

- The export has an acyclic control-flow graph of at most 512 blocks. Loops in helpers remain legal. A unique chain of moves connects each fresh vector to its local owner. Every borrow of that owner must have a single known call site. Existing region plans on the root and the experimental T5 stack trial exclude F2.
- An optional input reservation and a required zero fill use the last length argument, optionally widened from `i32` to `usize`. Exactly one mutable byte import fills that length on the linear entry path. The context must come from the original argument. All later uses are immutable and dominated by the fill. The required initialization of every byte by the foreign producer is an explicit host promise.
- Each destination starts empty. A reservation dominates its uses. Each has one terminal consumer using the original context. Up to two commits are permitted in a straight-line return tail. Helper calls cannot replace a descriptor, observe capacity, expose a mutable element reference or send the slice to another foreign operation. The analysis rejects ambiguous aliases, extra byte imports, unsupported locals, escaping references and exhausted budgets.
- The [binder](../compiler/service_plan.rs) verifies exact signatures, symbols, directions, output count and the companion definition in fresh compiler output. The 64-bit owner must supply a live immutable input and disjoint, private writable slices for the duration of a call. A fill must always supply the complete input and return zero. Consumers append their full arguments in order and return zero. Every other effect must be private and safe to replay. Removing scratch allocation and its possible failure must be unobservable under the host contract. A foreign callback signature alone cannot establish these properties.

**ARCO** keeps the standard export and emits a second implementation only for a verified transfer in checked optimization mode. For example, the packet module contains the following offer.

```llvm
; clust.buffers.v1 @relay(i64,usize)->i32 @acquire @publish 1
```

The [alternate entry](../compiler/src/llvm/ir_buffers.cl) accepts an extra pointer to a [BufferFrame](../runtime/service/src/lib.rs). Its eight machine words encode input address and length, two destination address and capacity pairs, and two initially zero committed lengths. The length guard precedes attaching the input. Each output starts with length zero. Bit 63 tags its capacity as fixed. Scalar and bulk writes respect the remaining capacity, including the speculative first append. A fixed slice cannot reach reallocation. Clearing each loan's drop stamp prevents deallocation on return and unwind.

A checked fault or short destination restores the prior fault site and sets the first committed length to `SIZE_MAX`. The owner discards the private attempt, including any written prefix, and calls the ordinary handler with fresh context. A successful call exposes only the committed lengths. An unavailable contract keeps the ordinary entry from the start. In particular, streaming producers, partial consumers, callbacks with visible side effects and observable allocation failures do not qualify.

The [in-memory adapter](../performance/todo/async_pg/src/native/http.rs) uses separate header and body slices within one owned send buffer. It shifts only the header next to the body and reports the committed range to the framed runtime. The runtime validates that range before sending and retains it across partial writes. Decoded text kept by the store still needs its own lifetime. This optimization does not remove all byte movement from an application. See the [measurements and boundary tests](../performance/results/2026-12-27/buffers/README.md).

### F3. Pricing direct access

The [F3 selector](../compiler/src/semantic/arco.cl) prices an already proven transfer. LIRA, COLI and SEAL make the same decisions as in F2. Both the original export and the checked direct entry retain their F2 ABI. A higher estimated payoff cannot relax a safety condition. The ordinary export remains available when the target has no cost data, the owner cannot satisfy the contract or a direct attempt fails before publication.

A framed owner may be waiting for every next request. Saving a small allocation and copy can reduce local CPU work while increasing the number of readiness turns needed for the same trace. Input length, the number of terminal outputs and whether the receive buffer already holds a suffix after the current frame are inexpensive signals. The compiler knows the output count. The owner knows the other two values after framing and before borrowing any memory. There is no timer, shared counter, per-connection learning or application name lookup.

| Verified transfer on Darwin ARM64 | Minimum bytes when isolated | Minimum bytes with a buffered suffix |
| --- | ---: | ---: |
| Input only | 384 | 0 |
| One or two private destinations | 0 | 0 |

For isolated input, the [calibration](../performance/results/2026-12-27/selection/pressure.csv) uses the smallest tested length at which the lower paired 95% bound for throughput gain is positive and stays positive at all larger measured sizes. The [archive checker](../performance/results/2026-12-27/selection/verify.py) derives the cutoff again from those samples and checks the actual bound values. The buffered price comes from sending the same seven records in one write. A suffix can be partial, so this is an estimate of pressure. Output producers retain the direct choice measured for F2. Neither observation establishes an optimal price for every handler, transport or hardware model. The 383-byte validation case lost 4.24% against direct F2, so the first profitable length can be smaller than the selected minimum. Targets outside the calibrated family retain ordinary execution for this step.

The compiler records two unsigned decimal minimums after the output count. An input-only handler and a packet relay might have these offers.

```llvm
; clust.buffers.v2 @inspect(i64,usize)->i32 @acquire 0 384 0
; clust.buffers.v2 @relay(i64,usize)->i32 @acquire @publish 1 0 0
```

[Owner::buffer_limits](../compiler/service_plan.rs) checks the service offer and all F2 host promises before returning either price. It rejects duplicate or unknown offers, noncanonical numbers, a buffered price above the isolated price and an unreachable buffered minimum. A v1 offer maps to two zeros. A host using only the unconditional binder accepts two zeros. The separate v2 tag lets older v1 parsers ignore the offer.

The [reference adapter](../performance/todo/async_pg/build.rs) passes the parsed integers to [BufferFrame::prefer_direct](../runtime/service/src/lib.rs). A payload exactly at the selected minimum qualifies. Only the current payload enters the frame. The suffix remains private to the receiver and is never part of the loan. The owner still validates the committed range, handles partial sends and can cancel a blocked writer. The selector adds no outstanding borrow across suspension. See the [diagnosis and independent validation](../performance/results/2026-12-27/selection/README.md).
