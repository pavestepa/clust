# Finish aggregate replacement and partial moves

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Extend [partial move tracking](../../compiler/src/llvm/ir_partial.cl) and [cleanup](../../compiler/src/llvm/ir_cleanup.cl) from [the implemented subset](../native-compiler-checkpoints.md#checkpoint-2-status) to legal replacement through a borrowed aggregate, nested computed projections and moves from owned nested elements. Handle overlapping parent and child paths. Keep illegal moves through loans rejected. Test the current 64-field and element mask boundaries before considering larger layouts.

## Acceptance

Compare [destructor traces](../../cli/tests/commands/destructor_traces.rs) and [managed vector cases](../../cli/tests/commands/managed_vectors.rs) on early exit, partial initialization, bounds failure, failed replacement, allocation failure and unwind. Evaluate indices once. Preserve the operation-specific commit point, skip vacant elements, destroy live siblings exactly once and abort on a second destructor fault.
