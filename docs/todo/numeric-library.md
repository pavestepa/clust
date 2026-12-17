# Generalize numeric library contracts

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work and acceptance

Extend the [scalar math module](../../stdlib/math.cl) from the current integer operations to explicitly supported numeric types. Define bounds, conversions and overflow policy per operation. Check extrema, equal arguments, invalid ranges and generic forwarding in both arithmetic modes. Compare diagnostics and values with equivalent explicit arithmetic.
