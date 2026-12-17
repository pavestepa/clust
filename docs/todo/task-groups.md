# Define lexical task groups

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Specify how a group owns child handles, result delivery and cancellation. Compare nested groups with [existing task scopes](../../runtime/src/continuation.rs). Cover normal scope exit, early return, a child failure and a waiting grandchild. Define which results may escape and which owner runs cleanup.

## Acceptance

Demonstrate deterministic fault precedence under injected yields, no runnable child using dead parent storage and no resource released twice. Compare overhead against equivalent manual spawn, join and cancellation. Keep group syntax subject to language review.
