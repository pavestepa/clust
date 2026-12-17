# Maintain a differential application corpus

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Preserve the [frozen inventory](../../performance/results/2026-12-17/puro-compiler/inventory/plan.json) and assembled Todo programs. Add current inputs to a separate manifest. For each file or project, record revision, build profile, operation, backend, expected status, streams, fault location, destructor trace and identity observations. Label fragments, intentionally invalid inputs, foreign calls and scheduler-dependent cases explicitly.

## Acceptance

Run [compiler mode comparisons](../../cli/tests/compiler_modes.rs) and both LLVM emitters under matching safety settings. Compare MIR or reference execution where supported. Record native rejections independently from Rust source fallback. Require every new refusal and every newly supported case to have a minimal regression.
