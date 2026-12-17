# Support nested suspended calls in TCP tasks

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Reduce the nested-frame rejection in [tcp_echo](../../examples/tcp_echo/main.cl) to a child that suspends inside another suspended call. Track result slots, parent continuation, fault edge, outstanding I/O and cancellation token through [frame emission](../../compiler/src/llvm/ir_frames.cl). Keep pinned storage live until the last completion. Reuse a slot only when lifetimes are proven disjoint.

## Acceptance

Run the [TCP regressions](../../cli/tests/commands/native_continuations.rs) on a host where loopback binding is permitted. Exercise partial echo, cancelled accept, cancelled receive, peer EOF, child failure and a waiting grandchild. Verify descriptor closure before join returns, owner cleanup and stable fault locations without invoking application Rust tools.
