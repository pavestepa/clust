# Prove phase mobility and measure dispatch cost

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

A work estimate can improve on the [existing loop-presence rule](../runtime-optimizations.md#compile-time-worker-selection). Additional phases may move when their entire live state is transferable.

## Experiment

Compare owner execution, current offload and cost-based dispatch across loop sizes, queue depths and worker counts. Include repeated calls, argument copies, a suspended caller with copy-out, worker faults and cancellation. Test borrowed slots, active kernel requests and owner-bound cleanup as rejection cases. Assess combined scheduler steps only where readiness and cancellation points remain equivalent.

## Decision

Require unchanged owner affinity, address stability, original fault location and commit order. Report submission count, dispatch crossover, latency and speedup. Defer resource mobility until kernel completion and ownership proofs cover it.
