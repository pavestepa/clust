# Prove buffer lifetimes across task boundaries

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Question

Can child work borrow or take ownership of compiler-derived storage and release it safely? [C9](../../performance/results/2026-12-17/puro-compiler/README.md#ownership-and-lifetime-limits) observed `E0950` for the shared parent buffer. Separate buffers produced `1273` on join and `173` on cancellation.

## Experiment and decision

Keep the separate-buffer cases as controls. Vary yields, parent and child completion order, delayed transfers, descendant cancellation and a live observer in the parent. Include collections with destructors and task-local backing storage. Observe each release and attempted reuse. Require rejection when a loan cannot be proved valid. Record which cases actually run inside the compiler and which use a derived workload.
