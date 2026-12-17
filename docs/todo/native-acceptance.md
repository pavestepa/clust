# Qualify the packaged compiler and service

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

After [backend coverage](native-backend-coverage.md), exercise the packaged compiler, matching runtime archive and Clang from outside the checkout. Build and run standalone inputs and manifests, link a C host, test static archives and check that application builds succeed without Rust tools. Pin a revision, include the [self-build](../../compiler/README.md#rebuild-the-compiler-with-clust) and record the full suite on supported hosts.

## Final comparison

Run the [HTTP, JSON and PostgreSQL experiment](../language-transition.md#application-performance-experiment) last. Keep request bytes, validation, responses, queries, data, hardware, pool size and concurrency identical. Compare COLI, PURO, equivalent Rust and the handwritten control where valid. Repeat with helpers extracted. Separate replay, in-memory and live results.

## Acceptance

Require matched output, fault order, cancellation and cleanup. Publish throughput, p50 and p99, CPU, allocations per request, retained bytes under delay, peak RSS, binary size and end-to-end clean and edited build ratios. Account for all unsupported cases and hosts. A blocked network run cannot close this task.
