# Complete typed foreign ownership boundaries

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Inventory remaining pointer-only public operations against the [FFI rules](../ffi.md). Put each behind a typed adapter. Record the owner, loan duration, ABI layout, retention, asynchronous completion, release method and failure path. Keep private storage primitives inaccessible to applications. Materialize ABI data at the boundary, conservatively retaining storage when retention is unknown.

## Acceptance

Test scalar imports, borrowed buffers, retained handles and supported exports with an independently compiled C host. Verify exactly-once release on partial failure, cancellation and unwind. Reject escaped temporary buffers and incompatible mutation. Check object and static library paths through [foreign lowering](../../compiler/src/llvm/ir_foreign.cl).
