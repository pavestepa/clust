# Reclaim allocations with a common lifetime

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

Compiler phase objects with a proven common end point may be cheaper to allocate and release together than individually. Compare with existing [arena reuse](../../compiler/src/puro/puro_arena.cl).

## Experiment

Group short-lived graph nodes or scratch data by verified last use. Compare individual allocation, an arena and a scoped region. Force early returns, cancellation, constructor failure, unwind, escaping elements and one long-lived observer. Keep an individual allocation path for uncertain lifetimes. Account for space retained until the last object expires.

## Decision

Verify individual destructor order, exactly-once cleanup, loan validity and failure behavior before reclaiming storage in bulk. Record requests, allocation traffic, peak live and reserved bytes, RSS and time. Reject a policy that retains large regions for rare long-lived elements without a measured compensating gain.
