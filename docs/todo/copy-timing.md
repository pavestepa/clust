# Choose when to copy a retained slice

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

Copying a small retained field before suspension can reduce peak live memory by releasing its backing buffer. The [transition example](../language-transition.md#native-compiler-direction) contrasts a 20-byte title with a 1 MiB request.

## Experiment

Use [COLI proofs](coli-storage.md) to force each legal choice among borrowing, immediate copying and deferred materialization. Sweep backing and field sizes, simultaneous requests and delay before release. Include another consumer that keeps the original buffer alive and a driver with unknown retention. Verify bytes, aliasing, writes, cancellation and release order.

## Decision

Compare peak retained bytes, copy traffic, throughput and p99 with a simple fixed policy. Reject selections that retain more bytes or increase latency without a justified improvement. Unknown retention cannot authorize early release.
