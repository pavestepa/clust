# Specify channel ownership and cancellation

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Prototype a bounded channel contract using the [native scheduler](../native-continuations.md). Define transfer on send and receive, close, queue saturation, waiter cancellation and delivery failure. Decide who destroys a message when the receiver disappears. Keep messaging distinct from [shared state](shared-state.md).

## Acceptance

Compare ordered delivery and blocking behavior at empty and full capacity. Test concurrent senders, cancelled receivers, channel closure and resource payloads. Require no lost wakeups, leaked messages or duplicated cleanup. Measure throughput, p99 and retained buffers against the historical control where its semantics agree.
