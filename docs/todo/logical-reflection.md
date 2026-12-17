# Evaluate opt-in logical reflection

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Proposal and test

Evaluate the [reflection proposal](../semantics/behavior.md#proposal--remaining-defaults) on a record with an omitted field, a packed representation and a split layout. Compare generated metadata and access control with a handwritten schema. Keep addresses, offsets, physical size and storage placement inaccessible.

## Decision

Require identical logical results and visibility across all verified representations. Measure executable size and compile cost with reflection enabled and disabled. Record unresolved privacy or compatibility issues before adopting an API.
