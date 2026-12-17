# P14 — Evaluate compiler plan selection on unseen projects

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Evidence

[P14](../../performance/results/2026-12-17/puro-compiler/p14/README.md) reached nine of nine held-out application minima with two rules. It reached 29 of 39 example minima against 33 for the fixed pair and missed the compiler minimum by 51.01% when its profile was withheld. [Async Todo](../../performance/results/2026-12-17/puro-compiler/todo-p14/README.md) produced identical executables with 52.10 ms direct and 57.39 ms selected emission.

## Hypothesis and experiment

Phase and graph features may predict which allocations overlap at peak better than source spelling. Hold out complete projects, including the compiler, across renames, helper extraction and edits. Include profiling and dispatch costs. Compare P9 + P10 at two rules and P9 + P10 + P11 at three on the same rounded P8 base. Include [P13](../../performance/results/2026-12-17/puro-compiler/p13/README.md), greedy and bounded search controls. Enumerate legal alternatives offline to measure the gap to the best observed result.

## Decision

Report time, live bytes, RSS, per-project regressions, build ratios and coverage of small examples. Keep P14 outside the default build and CLI. Reconsider only if unseen workloads improve after overhead, correctness holds and the build budget is met. Keep the direct configuration available as a control.
