# Semantic planning in native Clust

[Specification](../SPEC.md) · [Language transition](language-transition.md) · [Plan and status](native-compiler-checkpoints.md#semantic-planning) · [Measurement protocol](../performance/universality/README.md#semantic-planning)

This design asks which computation a region must perform and which algorithms implement that computation. A type describes possible values. The code, library contracts and consumers determine what is observable. For example, all five [study functions](../performance/universality/kernels.cl) have the same input and result types. Their obligations range from counting records to preserving breadth-first discovery order.

## Boundaries

```mermaid
flowchart TD
    A["Typed bodies and contracts"] --> B["Semantic MIR"]
    B --> C["COLI verification"]
    B -. "Proposed early summaries" .-> D["Logical operations and effects"]
    C --> D
    C --> E["Verified fallback"]
    D --> F["Equivalent algorithms"]
    F --> G["Storage and schedule selection"]
    C --> H["Validate access and cleanup"]
    G --> H
    H -->|Valid| I["Physical lowering and LLVM"]
    H -->|Unresolved| E
    E --> I
```

The first implementation consumes the verified semantic graphs inside the native planner. Moving summary discovery before COLI is a later experiment. A provisional graph can yield conditional arithmetic identities and candidate specifications. It cannot grant an alias, stability or lifetime fact. Recheck a summary against the final graph after ownership feedback or discard it. An invalid source must stay invalid even if a candidate could eliminate the offending access.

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

The current native implementation makes two passes over different representations. [S0](../compiler/src/semantic/semantic.cl) consumes the checked pre-ABI graph and PURO demand. The small per-function tag only determines which expensive proof to attempt. [Physical emission](../compiler/src/llvm/ir_emit.cl) checks the selected function after layout and calling convention decisions. The [bounded CFG cursor](../compiler/src/semantic/semantic_match.cl) follows operands from definitions through each observed use. Unknown operations, unsupported projections, mismatched successors or fuel exhaustion reject the match. The existing checked implementation remains available. The [ABI rejection path](../compiler/src/llvm/ir_abi.cl) clears logical tags as well as storage decisions.

| Candidate | Required evidence | Implementation boundary |
| --- | --- | --- |
| [Independent updates](../compiler/src/semantic/semantic_fold.cl) | One immutable input and a copied column, exact loop nests and mask, constant trip count from 0 to 255, no intermediate observer | Redirect one preheader after the copy. Retain the checked loop for lengths above 2²⁸. Use the original cleanup on both paths. |
| [Record count](../compiler/src/semantic/semantic_records.cl) | Verified byte search, borrowed range, entire literal predicate and outer count. The literal is 1–64 bytes, starts with the searched byte and contains no delimiter. | Search possible starts with `memchr`, then compare with `memcmp`. Advance one byte after a miss. Skip to the next delimiter only after a hit. Guard lengths above the signed 64-bit range. |
| [Byte sum](../compiler/src/semantic/semantic_simd.cl) | The checked PURO T1 and T3 proof covers all prefixes and the entire immutable input. | On ARM64, mask overlapping lanes of the last in-bounds vector. Inputs below 16 bytes use scalar loads. |
| [Dense byte table](../compiler/src/semantic/semantic_dense.cl) | Closed uses of a fresh owner, one dominating successful zero fill of at most 65,536 bytes, copied reads, at most 32 known call sites. Prove a strict upper bound for each index. | Preserve construction, capacity, initialization and destruction. Replace individual proven reads and writes with direct access. This rule currently requires a dense input representation. |
| [Maintained sum](../compiler/src/semantic/semantic_incremental.cl) | The same table proof plus an exact read-only observer summing all bytes into a zero-initialized unsigned 64-bit accumulator. | Reset the auxiliary total for each lifetime. Replace each update with `total - old + new` and the byte store. The old byte is at most the total. The new total is at most 65,536 × 255. No additional call may intervene. |
| [Weighted schedule](../compiler/src/semantic/semantic_schedule.cl) | A proved independent update and a supported native target. | Compare the portable 16-lane implementation and four dot-product block sizes. The cost proxy counts horizontal reductions per full 256-byte tile. The largest legal block needs two reductions. Other targets keep the portable version. |

The schedule comparison is deterministic and deliberately small. It has no model for the distribution of record lengths, candidate frequency, neighboring functions or code placement. The checked loop is the reference semantics. The equivalence arguments are implemented as conservative recognition rules with tests. An independent translation validator for arbitrary generated loops remains future work.

## Moving analysis earlier

The next boundary to test is the structurally valid graph before ownership feedback. Split the summary into a conditional computation and an explicit list of missing facts, such as a stable byte interval, distinct descriptors and a live owner through the last observation. COLI can then discharge those obligations alongside its existing checks. A change to a callee contract, version of a mutable place, escape, suspension edge or unwind path invalidates the dependent summary. Recompute affected summaries or discard them. Keep source validation independent of the chosen implementation.

A useful acceptance test is to recover the same specification from different correct loop shapes, then make one intermediate write observable. Only the first pair should select the fused implementation. The [measurement record](../performance/results/2026-12-26/semantic/README.md) distinguishes the original controls from a handwritten implementation of the same algorithm.
