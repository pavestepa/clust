# Extend the public networking library

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work and acceptance

See the [network contracts](../stdlib-network.md), [migration inventory](../stdlib-migration.md) and [STD4 checkpoint](../native-compiler-checkpoints.md#std4--network-services). Compare cooperative retries with direct driver wakeups for idle and active listeners. Exercise the [network tests](../../cli/tests/commands/stdlib_network.rs) on Linux and macOS under descriptor pressure, resolver saturation and interrupted writes. Track cancellation latency, descriptor reuse and peak resources alongside throughput.
