# Specify clocks and durations

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

For the console scope, see [STD2](../native-compiler-checkpoints.md#std2--console-applications) and the [API contracts](../stdlib-console.md#time-diagnostics-and-testing). See the [clock and duration cases](../../cli/tests/fixtures/stdlib/clocks.cl) and the [repeated sleep and cancellation case](../../cli/tests/fixtures/stdlib/sleep.cl).

## Work and acceptance

Extend [time wrappers](../../stdlib/time.cl) with monotonic clock and duration contracts. Define units, rounding and overflow while keeping platform clocks behind a narrow adapter. Test zero and long waits, cancellation racing a wakeup, repeated sleeps and terminal errors. Verify an expired timer cannot resume or destroy a task twice.
