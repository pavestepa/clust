# Finish long-range interface inference

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Follow receiver types from callers through constructor arguments, fields, factories, closures and mutually recursive call groups. Reuse bounded [specializations](../../compiler/src/check/specialize.cl). Select the uniform representation when runtime choice, heterogeneous storage, unknown callers or a specialization limit prevent a proof.

## Acceptance

Compile one factory with two concrete writers. Check MIR or LLVM for both direct calls, then verify correct dispatch for a runtime-selected writer. Test separate compilation against the exported ABI. Measure specialization count, fallback frequency, binary size and clean and edited build cost.
