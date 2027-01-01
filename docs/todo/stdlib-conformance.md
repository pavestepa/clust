# Verify the public standard library

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

For the console scope, see [STD2](../native-compiler-checkpoints.md#std2--console-applications) and the [API contracts](../stdlib-console.md#streams-and-buffers). Use the [console examples](../../examples/README.md#console-programs) and [boundary tests](../../cli/tests/commands/stdlib_system.rs) for the synchronous CLI workload.

## Work

Implement the [release programs](../language-transition.md#standard-library-release-gate) using public APIs. Provide reusable test support for expected values, faults, cleanup, timeout and cancellation. Record each API's effects, ownership, loans, portable errors, platform matrix, dependencies and benchmark expectations in the [inventory](../stdlib-migration.md).

## Acceptance

Exercise EOF, invalid input, timeout, cancellation, resource exhaustion and failure during cleanup. Run each program against the matching supported drivers. Compare behavior and release performance before retiring a bootstrap adapter. Document missing modules and unsupported platforms individually.
