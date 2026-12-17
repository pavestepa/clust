# P12 — Reduce intermediate LLVM output storage

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

The [P11 measurements](../../performance/results/2026-12-17/puro-compiler/p11/README.md) found a 271.52 MB body buffer live during fault-site emission. Releasing completed segments sooner could reduce the emission peak. Earlier feedback already reached 912.04 MB, so check the peak across the entire process.

## Experiment

Compare the contiguous [LLVM module builder](../../compiler/src/llvm/ir_module.cl) with completed function segments and a bounded output sink. Include late validation failures, rejected PURO plans, retries, failed writes and unwind. Keep output private until a plan is committed. Never let a discarded attempt leak a partial module or overwrite a working artifact.

## Decision

Require identical successful LLVM bytes, stable fault locations and deterministic self-builds. Measure bytes retained, bytes copied, write calls, peak live payload, process RSS and elapsed time. Keep P12 deferred until the end-to-end benefit is measured.
