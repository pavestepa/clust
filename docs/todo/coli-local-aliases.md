# Allow sequential mutation through local aliases in COLI

[Task index](README.md#language-work-and-open-proposals) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Implementation status

The first implementation is in [native COLI](../../compiler/src/coli/validation.cl) and the [Rust checker](../../compiler/rust/core/src/mir/borrow_check/conflicts.rs). It reuses MIR provenance and existing return facts at a reported overlap. A named whole-object borrow keeps one non-copy local owner alive. A scalar field update or a fresh whole-object reborrow can complete before the next use. Temporary call arguments retain their ordinary loans. Every other conflicting loan still has to pass. No new call summaries, code generation mode or runtime ownership mechanism is needed.

The [CLI tests](../../cli/tests/local_aliases.rs) exercise both implementations, both PURO settings, branch and loop updates, a redirected alias, return and panic cleanup, and overlapping arguments. The [LSP test](../../lsp/vscode/test/server.js) edits a valid use into a replacement and a write through a read-only name, then restores it. See the [experiment](../../performance/results/2026-12-19/coli-local-aliases/README.md) for scope and measurements.

Still open are operands with several possible origins at a join, broader projections, and a more precise treatment of indirect calls. The extra proof currently declines functions with suspension or an indirect call, even if an individual call is unrelated.

### Measurement follow-ups

- With 512 separate writes and one live alias, checking took 18.01% longer and building the object took 2.44% longer than moving the alias after those writes. Test caching the descriptor use classification per binding on the first eligible conflict. Preserve individual access checks and zero additional analysis on the old success path. Repeat the [sequence test](../../performance/coli-local-aliases/sequence.py).
- The [RSS investigation](../../performance/results/2026-12-19/coli-local-aliases/rss/README.md) found no repeatable +17.19% regression on the IR smoke check. Twelve new pairs gave +0.17% with a 95% interval of −4.78% to +5.26%. Both drivers had identical allocation order, lifetimes and requested peak. Track page residency and the shared body feedback peak under [compiler performance](compiler-performance.md).

## Goal

Let several local names refer to one object in a single task. A later read through one name should see a completed write through another. COLI must prove the owner remains alive and each write has exclusive access for the duration of the operation. Keep the existing syntax, one cleanup obligation and static checks. Creating an alias must require no heap allocation, reference count, runtime borrow check or implicit clone.

## Compatibility contract

**The existing COLI proof takes priority.** Keep every previously accepted program valid with the same ownership decisions, inferred call contracts, observable behavior and cleanup. Use the extra proof only when the existing checker would reject a potentially sequential access through a local alias.

| Existing COLI result | Required action |
| --- | --- |
| Proof succeeds | Use the original evidence and lowering. Skip all additional alias analysis, including summary construction. |
| A local write conflicts with an alias kept live by a later use | Check only the conflicting operation, the aliases that can reach it and the callees needed to prove their effects. Reuse existing facts. |
| A move, replacement, lifetime violation, overlapping call arguments or another independent error | Preserve the rejection. Never select the extra proof by diagnostic code alone. Several distinct failures share `E0381`. |

If the extra proof succeeds, resolve only that conflict and continue all ordinary checks. Keep other diagnostics, even in the same function. If the proof is inconclusive, retain the original error, location and notes. Never rerun the entire program under weaker rules. Keep evidence tied to the exact MIR being verified. Revalidate changed MIR as usual.

## Reproduction

Run this example with both compilers and open it in the language server.

```clust
class Counter {
    pub value: i32
    new(initial: i32) { self.value = initial; }
    pub fn increment(var self) { self.value += 1; }
    pub fn read(self): i32 { return self.value; }
    drop() { self.value = 0; }
}

fn relay(c: Counter): Counter { return c; }
fn foo(var c: Counter) { c.value = c.value + c.value; }

fn main(): i32 {
    var counter = Counter.new(3);
    counter.increment();
    let alias = relay(counter);
    foo(counter);
    return alias.read();
}
```

At `151c450`, `relay` returns a borrow of `counter`. The later read keeps that borrow live, so `foo(counter)` triggers `E0381`. The owner has not moved. With the new proof the result is **8**. Adding the independent `[Clone]` values 5 and 9 from the [classes example](../../examples/classes/main.cl) gives **22**. A scalar read before the write still yields **4**.

## Proposed rules

| Case | Required behavior |
| --- | --- |
| `var b = a` from a writable, non-Clone object | Either name may mutate the same object in separate operations. Rebinding an alias redirects only that name. |
| `let c = b` or a read-only result of `relay(b)` | Reads observe later writes. Writing through `c` or deriving write permission from it remains illegal. |
| Ordinary assignment of a `[Clone]` value | Copies stay logically independent. Preserve the separate `[Copy]` rules. |
| A call with a `var` argument or receiver | Hold exclusive access for the entire call, including callbacks and write-back. Reject overlapping read/write or write/write arguments even through different names. |
| Move, replacement or end of scope | Keep the object alive for every valid observer. Reject invalidation of a live alias and destroy each owner exactly once, including on unwind. |

Start with whole local objects whose origin and lifetime are known. Preserve existing restrictions for interior borrows, escaping captures, opaque calls, suspension and cross-task access. Independent [strong owners](strong-owners.md), [mutable graph links](mutable-links.md) and [cross-task lifetimes](cross-task-lifetimes.md) have separate investigations.

## Implementation plan

1. **Record the baseline and define the contract.** Capture the example, direct assignment and two writable aliases as regression cases. Record diagnostics before changing them. On adoption, align [SPEC sections 9.4–9.9](../../SPEC.md), the [transition](../language-transition.md) and [assignment rules](../semantics/behavior.md#assignment-and-authority). Specify that a local name can keep an owner alive between accesses without reserving a continuous read or write.
2. **Add a local proof at the conflict site.** In [validation](../../compiler/src/coli/validation.cl), classify the conflict before reporting it. Only for eligible cases, follow existing [provenance](../../compiler/src/coli/provenance.cl) through assignments, rebinding, branches and loops. Distinguish idle names from active accesses. Require safe access for every possible origin at a join. Check all overlapping loans at the site, including those hidden by an earlier conflict. Test alternating writes through two names followed by reads through both.
3. **Follow identity across calls on demand.** Consult existing [return and write facts](../../compiler/src/coli/returns.cl) first. Derive any extra facts locally for the failed proof without changing an accepted callee's contract. Distinguish forwarding from fresh results, consumption and retention. Test a call to `forward(x)` that returns `relay(x)`, writable receivers, conflicting arguments, nested calls and reentrant callbacks. Preserve the rejection if a callee may invalidate the alias or keep a conflicting access live.
4. **Align the tools and code generators.** Mirror the rules in the [Rust checker](../../compiler/rust/core/src/mir/borrow_check/README.md) used by the [LSP](../../lsp/src/analysis.rs). Reclassify only the sequential cases in [nmm.rs](../../compiler/rust/core/tests/nmm.rs). Verify MIR, interpreter behavior, generated Rust and LLVM. Limit exclusive references and LLVM `noalias` assumptions to proven access intervals. Check that PURO preserves reads after writes, fault order and cleanup.
5. **Validate and measure.** Run the matrix below, repeat the [self-build](../../compiler/README.md#rebuild-the-compiler-with-clust) and publish paired results under `performance/results/<date>/`. Record the rollout decision in the checkpoint record. Source acceptance must be independent of PURO and inlining.

## Acceptance tests

- Freeze a corpus accepted by the current COLI. Require zero invocations of the extra proof and zero extra summary builds on that corpus. Compare acceptance, inferred contracts, outputs and cleanup with the pinned baseline. Compare emitted LLVM IR under identical inputs, paths and flags to catch unintended changes to lowering.
- In one module, combine a previously accepted function, the failing `relay` example and a genuine conflict. Trace proof attempts in a test build. Only the sequential conflict should trigger the extra proof. Verify that an unrelated error in the same function also survives. Move the read before the write and verify that the extra proof stops running.
- Compare `check`, `emit-llvm` and release execution with and without `--by-rust-compile`, each with PURO enabled and with `--coli-only`. Verify LSP diagnostics on the same buffers before and after edits.
- Require the results above, correct reads after branch joins and loop iterations, and unchanged observations after alias rebinding. Use an observable destructor trace to check one drop in the correct order on success, early return and panic.
- Keep negative tests for read-only promotion, simultaneous conflicting arguments, use after transfer, escaping a dead local, a stale element after storage replacement, and an active loan held by a callback or suspended task. Preserve useful source locations and distinguish a conflict from a move.

## Performance targets

Report previously accepted programs separately. Require no extra analysis on their successful path and investigate any measurable regression. The limits below apply to workloads that need the extra proof. Compare newly accepted programs against an equivalent single-name implementation and run that control on both revisions. Use runtime inputs and verify output so constant folding cannot hide the cost. Follow the [shared controls](README.md#shared-experiment-controls).

| Metric | Proposed limit |
| --- | --- |
| Additional allocations caused by local aliases | 0 |
| Application elapsed time and peak RSS | At most +2% each |
| Clean and edited compilation time | At most +15% each |
| Compiler peak RSS | At most +20% |

Measure direct and forwarded aliases, [point updates](../../performance/bench/point_step.cl), [disjoint array updates](../../performance/bench/array_axpy.cl), the [Todo backend](../../performance/todo/README.md) and compiler builds. Inspect optimized IR and assembly for redundant loads, lost vectorization and unexpected allocation. Report paired 95% intervals per workload. Mark a threshold crossing as inconclusive and investigate confirmed regressions before rollout. Retain the separate [C9 and application build requirements](compiler-performance.md#acceptance).
