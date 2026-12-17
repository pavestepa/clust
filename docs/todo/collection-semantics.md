# Evaluate ordered collection operations

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Proposal

Use the [proposed collection defaults](../semantics/behavior.md#proposal--remaining-defaults) as a candidate. Compare eager ordered map and filter, short-circuit any and all, stable sorting and insertion-ordered maps with alternative implementations. Include iteration over mutable and aliased inputs.

## Decision

Test callback traces, equal-key ordering, early exit, exceptions and per-element destruction. Allow fusion only with equivalent effects and cleanup. Record the chosen public contract separately from representation choices. Keep unapproved defaults provisional.
