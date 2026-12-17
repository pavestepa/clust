# Reuse unchanged ownership and return contracts

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

[Feedback and final validation](../../performance/results/2026-12-17/puro-compiler/README.md#diagnostic-evidence) can ask for equivalent return information. Matching call counts alone cannot establish that the facts are reusable.

## Experiment

Trace [body checks](../../compiler/src/check/bodies.cl), [return and write inference](../../compiler/src/coli/returns.cl) and [validation](../../compiler/src/coli/validation.cl). Record the input graph, types, ownership modes, loans and callee summaries. Compare reused contracts against fresh inference in the same build. Change a body, a type, a callee and a graph edge independently, including a recursive group and a rewrite that changes a returned view.

## Decision

Invalidate stale evidence and retain physical validation on changed MIR. Require identical summaries, acceptance, diagnostics and cleanup. Measure avoided inference calls, cache size, validation time and peak live memory. Keep this experiment distinct from [skipping whole functions](incremental-analysis.md).
