# Test PURO after refactoring and project growth

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

Dataflow summaries should keep optimizations effective when helpers move work across function and module boundaries.

## Experiment

Use the [scale harness](../../performance/bench/puro/scaling.py) as a starting point. Compare inline and helper-based programs, then generate 10,000- and 100,000-line projects with wide module fan-out, deep calls, repeated generics and recursive groups. Change one function in a warmed copy and repeat from a clean tree. Verify results against full recomputation and the Rust control.

## Decision

Record visited summaries, optimized IR, allocations, compiler time and RSS, linked size, and application performance. Count unrelated invalidations. Gains disappearing after extraction, broad invalidation or a failed clean or edited build ceiling refute the claim for that workload.
