# Define discard behavior for owned task results

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Model a task cell holding an initialized resource result. Specify ownership at publication, join, cancellation, dropped handles, failed publication and descendant cleanup. Use [the native continuation protocol](../native-continuations.md) and [frame implementation](../../runtime/src/native_frame.rs). Preserve the current rejection until every discard path is defined.

## Acceptance

Test a successful join, cancellation on either side of completion, an unjoined child, unwinding and a destructor that itself fails. Require exactly one final owner or exactly one destruction, no early publication and the original fault order in each schedule.
