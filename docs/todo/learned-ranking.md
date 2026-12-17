# P6 — Compare learned and deterministic ranking

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Prerequisite

Begin only after [deterministic planning](regional-planning.md) meets its budget. This is separate from the [P14 compiler selector](p14-plan-selection.md).

## Hypothesis and experiment

A small model trained on measured legal alternatives might improve project-level choices. Split training and evaluation by project before generating variants. Pin samples, weights and toolchain. Rank exactly the same verified alternatives with deterministic scoring and the model. Include inference, feature collection and fallback costs. Preserve a deterministic path for unavailable or out-of-domain predictions.

## Decision

Retain the model only for repeatable held-out gains within both build ceilings. A score can never establish legality. Report sensitivity to naming, refactoring, target and code size alongside all regressions.
