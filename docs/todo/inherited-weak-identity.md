# Preserve weak identity across inheritance

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Default native coverage

Native lowering follows the active class through the base representation and checks the concrete payload generation before rebuilding a callback receiver. The example returns 14. Broader combinations of movement, suspension and multiple levels of inheritance remain under review. The separate Rust LLVM emitter still has its original restriction.

## Work

Use [clust_weak_identity](../../examples/clust_weak_identity/main.cl) to extend [weak lowering](../../compiler/src/llvm/ir_weak.cl). Preserve a single observed identity through base views, moves, container growth and suspension. Keep generation checks across address reuse and expire observers before user cleanup. Enforce a scoped read-only callback after ownership feedback.

## Acceptance

Run in both optimization modes and profiles. Require stdout lines 1 and 9 and exit status 14 without application Rust tools. Add multiple observers, parent and child backedges, expired handles and a consuming callback rejected with `E0404`. Keep the [weak-vector fault investigation](weak-vector-unwind.md) independent.
