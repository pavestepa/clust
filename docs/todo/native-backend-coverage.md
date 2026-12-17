# Complete native backend coverage

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Scope

Close the gap between a program passing semantic checks and running through the default [Clust driver](../../compiler/src/driver/driver.cl). Compare against the explicit Rust implementation and its source backend where supported. Keep invalid inputs, standalone fragments, platform restrictions and unsupported language proposals in separate categories.

## Starting cases

The [promotion checks](../native-compiler-checkpoints.md#promotion-checks) found 51 successful emissions among 55 example and benchmark inputs per mode. Both LLVM emitters rejected the same four examples. Four additional fragments in the frozen corpus need their enclosing programs. The figures refer to different input sets.

| Input | Missing behavior | Regression to keep |
| --- | --- | --- |
| [clust_weak_identity](../../examples/clust_weak_identity/main.cl) | [Inherited weak identity](inherited-weak-identity.md) | Output lines 1 and 9, exit 14 |
| [file_read](../../examples/file_read/main.cl) and [file_write](../../examples/file_write/main.cl) | [Owned file requests](native-file-io.md) | Offset, EOF, short transfer and cleanup |
| [tcp_echo](../../examples/tcp_echo/main.cl) | [Nested continuations](nested-continuations.md) | Echo, cancellation and closed descriptors |
| [Worker fixtures](../../cli/tests/commands/native_continuations.rs) | [Spawn signatures](native-spawn.md) | Ownership transfer, join result and child cleanup |
| [Scalar output fixtures](../../cli/tests/commands/scalar_output_and_assertions.rs) | [Floating-point output](scalar-output.md) | Exact bytes, including newlines |

## Reproduce a refusal

After [building the toolchain](../../compiler/README.md#build-and-verify), run from the repository root.

```sh
target/release/clust check examples/clust_weak_identity/main.cl
target/release/clust emit-llvm examples/clust_weak_identity/main.cl --release
```

The first command currently passes. The second exits with status 1 and reports `native weak identity requires a concrete class target`. Repeat the two steps with `file_read`, `file_write` and `tcp_echo` to capture their separate diagnostics.

## Work

1. Extend the [comparison corpus](native-corpus.md) before changing lowering. For each accepted input that still fails, capture the failing phase, smallest reproducer, semantics and emitted diagnostic. Review refusal sites beyond the published examples.
2. Finish [aggregate cleanup](aggregate-cleanup.md), [foreign contracts](foreign-contracts.md), [interface inference](interface-inference.md) and [COLI storage choices](coli-storage.md). Resolve each supported operation at its own boundary. Keep safety checks on failure paths.
3. Replace each expected limitation in [compiler_modes.rs](../../cli/tests/compiler_modes.rs) and the affected runtime tests with a positive LLVM and execution regression as it lands. Retain the explicit Rust control. Update the [example index](../../examples/README.md#compiler-coverage) and [CLI guide](../cli.md).

## Acceptance

Run debug and release builds with default PURO and `--coli-only`. Use invalid `CLUST_RUSTC` and `CLUST_CARGO` paths for native application builds after bootstrapping. Confirm equivalent exit status, streams, failure locations, identity, cancellation and destructor order. Every valid case in the agreed profile must execute natively. Preserve intentional diagnostics for illegal programs. Finish with [packaged and service acceptance](native-acceptance.md). Record any unresolved case in the checkpoint record.
