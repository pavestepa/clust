# Move portable collection storage policy to Clust

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Audit [vector storage](../../stdlib/vec.cl), allocation, layout, element moves and destruction. Separate portable algorithms from trusted raw primitives. Document the migration path for public `Array<T>` and existing vector users. Coordinate [iteration behavior](collection-semantics.md) and [assignment](array-assignment.md).

## Acceptance

Compare growth, reserve, replacement, partial initialization, allocation failure and destructor order with [managed vector tests](../../cli/tests/commands/managed_vectors.rs). Account for the remaining privileged operations and justify each one with a lifetime and failure contract.
