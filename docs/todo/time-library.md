# Specify clocks and durations

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work and acceptance

Extend [time wrappers](../../stdlib/time.cl) with monotonic clock and duration contracts. Define units, rounding and overflow while keeping platform clocks behind a narrow adapter. Test zero and long waits, cancellation racing a wakeup, repeated sleeps and terminal errors. Verify an expired timer cannot resume or destroy a task twice.
