# Fuse compatible compiler passes

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

Traversals with compatible dependencies can share one walk over immutable inputs. Start from the [MIR and COLI stages](../../compiler/src/README.md) and count visits before proposing a pair.

## Experiment

Compare the existing order with a fused traversal over the same graph or collection. Track reads, writes, convergence dependencies and observable effects. Include early exits, diagnostic ordering, a graph mutation, a later check that can fail, and cancellation. Keep passes separate whenever a consumer needs the complete output of its predecessor.

## Decision

Require equivalent outputs, proof inputs, faults, cleanup and cancellation. Measure visits, temporary storage, wall time and peak RSS. Reject fusion if it changes ordering or recomputes enough work to erase the gain.
