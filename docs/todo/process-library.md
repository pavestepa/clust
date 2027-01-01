# Define process and environment access

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

For the console scope, see [STD2](../native-compiler-checkpoints.md#std2--console-applications) and the [API contracts](../stdlib-console.md#environment-and-child-processes). The [process fixture](../../cli/tests/fixtures/stdlib/process.cl) exercises argument boundaries, missing and empty variables, failed launches and child exit status.

## Work and acceptance

Use the [standard library release gate](../language-transition.md#standard-library-release-gate) to define argument, environment and process contracts. Specify encoding, missing values, errors and handle lifetimes on supported systems. Exercise empty and non-ASCII arguments, a missing key, a failed launch and propagation of a child exit code. Check cleanup on every exit.
