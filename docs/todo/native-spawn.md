# Support remaining native spawn signatures

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Start with the unsupported spawn signature in [the worker tests](../../cli/tests/commands/native_continuations.rs). Separate synchronous scalar jobs from suspending or resource-bearing children. Give each accepted submission a tracked result cell, cancellation state and a single owner of transferred arguments. Respect [worker mobility](../../compiler/src/llvm/ir_worker.cl) and keep caller-owned storage pinned while a child may access it.

## Lifecycle to verify

The task cell transitions from pending to complete to consumed. Retain the result storage, waiting frame and child cancellation token. Compare with the [reference continuation code](../../runtime/src/continuation.rs) for child token creation, `Step::Fork`, `finish` and `child_finished`. Joining a completed child consumes its result. Joining a pending child registers the waiting frame. Cancellation signals the token and drains the child. Dropping an unjoined handle cancels pending work. A child fault must resume the parent on the original MIR unwind edge.

## Acceptance

Test successful completion, rejected transfer, join, dropping an unjoined handle, cancellation, worker faults, repeated jobs and suspended copy-out. Compare owner cleanup and result publication with the Rust control. Confirm the mixed fixture returns 7, prints 7 and reports five submissions under its recorded settings.
