# Compare direct calls, stackless frames and private stacks

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

Lifetime-aware placement can reduce frame allocation without retaining large inactive stacks. Follow the [placement contract](../language-transition.md#placement-and-coli-scheduling-contract) and [proposal](../semantics/behavior.md#proposal--remaining-defaults).

## Experiment

Compare legal direct calls, reusable stackless slots, arenas, private task stacks and stable heap frames. Vary recursion, depth, fan-out and cancellation. Account for guard space, stack creation, simultaneously live children, borrowed views and the maximum live frame set. Use the existing [frame plans](../../compiler/src/puro/puro_frames.cl) as a control.

## Decision

Reject moves of pinned loans, overlapping slot reuse, missing cleanup and changed cancellation behavior. Publish allocation count, stack depth, committed and retained memory, RSS and scheduling cost per workload.
