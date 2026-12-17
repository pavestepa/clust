# Bound dynamic string retention

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

Dynamic joins currently keep backing bytes until executable shutdown. A proven final use may allow earlier reclamation while retaining the existing literal and borrowed-slice paths.

## Experiment and decision

Trace [text storage](../../runtime/src/text.rs) and [LLVM string lowering](../../compiler/src/llvm/ir_string.cl). Compare repeated joins with returned slices, aliases, helper extraction, suspension and cancellation. Require unchanged UTF-8 bytes and lifetimes. Measure retained bytes after repeated requests, allocations and latency. Reject early reclamation while any observer survives.
