# Extend transitive callable effect inference

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Model mutation, capture, foreign calls, suspension, panic, divergence and cleanup across helper calls. Compare direct, generic, recursive and indirect targets against the [callable contract](../semantics/behavior.md#closures-and-effects). Treat unknown effects conservatively. Check effects when verifying a [shared callback](../../compiler/src/check/shared_calls.cl).

## Acceptance

Accept proven pure helpers while rejecting an effect hidden behind a helper, recursion or an escaping capture where a restricted callback is required. Preserve observed call order, fault timing and cleanup. Record remaining conservative rejections.
