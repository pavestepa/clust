# Extend the public networking library

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work and acceptance

Move socket setup in [the network library](../../stdlib/net.cl) behind a documented platform ABI. Define additional address families, UDP and DNS contracts including address lifetimes, timeout, cancellation and diagnostics. Verify partial TCP transfers, datagram boundaries, lookup failure and descriptor reuse. Record the platform coverage of each operation in the [migration inventory](../stdlib-migration.md).
