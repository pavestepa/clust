# Extend Option and Result operations

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Extend [Option](../../stdlib/option.cl) and [Result](../../stdlib/result.cl) with mapping and propagation operations consistent with [callable effects](effect-inference.md). Keep exhaustive matching as the reference. Treat any new propagation or recovery syntax as a [separate language proposal](../semantics/behavior.md#proposal--remaining-defaults).

## Acceptance

Cover absent and error variants, resource-bearing payloads, skipped callbacks, early exits and a failing callback. Require the original first failure and exactly-once destruction. Verify elimination of unused result storage only where these observations agree.
