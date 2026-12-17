# Compare regional planning with local rules

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

A bounded search can account for competing uses and overlapping lifetimes better than independent greedy choices.

## Experiment

Generate small graphs with shared producers, alternative consumer layouts, recursive components and competing owners. Enumerate legal plans, then compare local greedy rules, [bounded search](../../compiler/src/puro/puro_search.cl) and the best measured alternative at equal budgets. Include conversion costs, simultaneous frames and scheduling. Test deterministic fallback when the budget expires, invalidate summaries on edit and repeat on another target.

## Decision

Report observed time and memory gaps, compiler work, code growth and reproducibility per graph. Prefer the simpler rule when search rarely helps, repeatedly misses the measured best choice or exceeds the [build budget](../native-compiler-checkpoints.md#build-time-and-code-size-budget). Limit claims to the tested alternatives.
