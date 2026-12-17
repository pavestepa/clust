# Explain PostgreSQL tail latency before tuning the pool

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

The [native latency profile](../../performance/todo/README.md#native-latency-profile) attributes much of the slowest requests to waiting for a session. The readiness interval also includes server work and transport. A larger pool may move the bottleneck.

## Experiment

Keep the recorded default at 16 sessions. When tuning resumes, repeat a longer 64-connection profile, then rotate 8, 16 and 32 sessions at fixed concurrency and query mix. Record pool admission, server-side SQL time, transport, readiness and scheduler queues separately. Only then compare direct handoff, pipelining and batching individually. Repeat Linux readiness measurements.

## Decision

Require equivalent transactions and response bytes. Report paired throughput, p50, p99, CPU, RSS and queue depths with raw samples. Keep the existing default if gains are inconclusive or tail latency shifts elsewhere.
