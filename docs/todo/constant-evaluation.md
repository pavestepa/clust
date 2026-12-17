# Bound compile-time evaluation

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Proposal and test

Evaluate the [compile-time proposal](../semantics/behavior.md#proposal--remaining-defaults) using [current constant handling](../../compiler/src/check/constants.cl). Limit evaluation to deterministic computations with a termination argument and a fixed budget. Test recursion, overflow, exhausted budgets, effects and a branch whose failing expression is never evaluated.

## Decision

Preserve runtime behavior for optional folds that cannot be proven or completed. Report a precise diagnostic when a required constant cannot be evaluated. Compare emitted code and compile cost across repeated builds. Keep new language behavior subject to specification review.
