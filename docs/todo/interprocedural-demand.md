# Extend field and lifetime summaries across calls

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

Precise summaries may let a caller shrink storage even when helper functions observe or update distinct fields. Start with [connected layouts](../../compiler/src/puro/puro_network.cl) and the [generalization study](../puro-generalization.md#general-field-and-call-summaries).

## Experiment

Compare direct calls, known indirect targets and recursive groups. Add aliases, multiple mutable consumers, a borrowed return and a descriptor that escapes through an opaque call. Trace field reads, write-back paths and length changes to a fixed point. Preserve the conservative owner when the target or mutation set is unknown.

## Decision

Verify agreement with the baseline for changed fields, untouched siblings, bounds failures, old-value destruction and negative alias tests. Count removed loads, retained bytes, code growth and summary cost. Report which boundaries still force full materialization.
