# Select data representations from observed use

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

A layout chosen from field demand and traversal patterns can reduce traffic after accounting for conversions. [Connected packed rows](../../performance/results/2026-12-16/puro-db/README.md) provide a starting control.

## Experiment

Force each legal plan for arrays of structures, split columns, packed rows and deferred copying. Use single-field scans, whole-row reads, random updates, nested records, repeated allocation sites and a consumer that retains an alias. Include the cost of constructing, converting and writing back each representation. Extend the [field planner](../../compiler/src/puro/puro_columns.cl) only where COLI can prove identity, mutation, escape and destruction constraints.

## Decision

Compare traversal time, cache behavior where available, retained and peak bytes and conversion cost. Check replacement, exceptions, aliases and cleanup. Reject choices that win only when conversion is excluded. Compare with [copy timing](copy-timing.md) separately.
