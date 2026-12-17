# Measure what demand analysis adds to LLVM

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

Consumer demand can eliminate work that remains after the same LLVM pipeline optimizes baseline MIR.

## Experiment

Start with the [reduction fixture](../../performance/bench/puro/reduce.cl). Compare the same producer and consumer with PURO on and off. Vary length, reuse, helper extraction, multiple consumers and a forced retained sequence. Compare analysis-only explanations against baseline emission. Extend to predicates, checked sums and calls only with a proof of effect and fault order. Verify malformed input, a late producer fault and an earlier potential consumer overflow.

## Decision

Compare optimized IR, allocation traces, elapsed time and build overhead. Reject an invalid plan even if faster. If LLVM removes the same intermediate or the planning cost consumes the improvement, record that case as evidence against extending the rule.
