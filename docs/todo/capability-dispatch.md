# Complete erased capability dispatch

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Follow [independent capabilities](../semantics/behavior.md#independent-capabilities) through generic forwarding and runtime selection. Compare concrete specialization with a uniform dynamic representation. Carry only the operations justified by the declared capability set. Follow the [interface inference task](interface-inference.md) for cases where a concrete receiver remains known.

## Acceptance

Check that a capability cannot be recovered after erasure without evidence. Test independently derived operations, unsupported calls and runtime-selected implementations. Compare dispatch targets and cleanup in the two compiler implementations.
