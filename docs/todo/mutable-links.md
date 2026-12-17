# Test mutable links across branches and backedges

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Question

Can [graph storage](../../compiler/src/puro/puro_graph.cl) preserve edits observed via a second path when the update passes through a helper and a join? [C9](../../performance/results/2026-12-17/puro-compiler/README.md#ownership-and-lifetime-limits) established indexed updates through a whole mutable array only.

## Experiment and decision

Change a successor on both branch arms and in a loop. Observe the new value through another valid path. Compare the indexed control returning 2 with a direct link where expressible. Retain the indexed temporary and overlapping exclusive loans as negative controls. Check replacement and stale references. Reject a layout if the visible update, ownership diagnostics or invalidation changes.
