# Adapt array capacity to argument counts

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

Short MIR argument lists may use less memory with a smaller first allocation. The [layout census](../../performance/results/2026-12-17/puro-compiler/p10/README.md) found 157,689 single-node lists among 190,913 nonempty arrays. The observed 111.08 MB reservation held 33.96 MB of initialized data.

## Experiment

Replay empty, singleton, short, long and unexpectedly growing lists. Compare current growth, predicted initial capacity and bounded growth policies. Separate logical capacity from physical bytes. Preserve observable capacity, the initialized prefix and the failure path if growth cannot complete. Include allocation failure and destructor tests from [managed vectors](../../cli/tests/commands/managed_vectors.rs).

## Decision

Report reserved and initialized bytes, peak live payload, extra growth calls, bytes copied, RSS and elapsed time. Reject policies that change observable results or merely exchange lower reservations for repeated copying on common inputs.
