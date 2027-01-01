# Verify array aliasing and explicit copies

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Apply the [assignment rules](../semantics/behavior.md#assignment-and-authority) to all element types. Check that ordinary assignment preserves aliases where specified. Require `Copy` elements for legacy `.copy()` and allow `.clone()` on ordinary models. Cover fixed arrays and growable literals, generic bounds, aliases that trigger growth and elements with destructors.

## Acceptance

Show writes through one alias are visible to the other, while an explicit copy of an eligible array evolves independently. Test explicit cloning of ordinary elements and the separate `Copy` bound on `.copy()`. Check that managed insertion transfers ownership and borrowed reads cannot outlive replacement.
