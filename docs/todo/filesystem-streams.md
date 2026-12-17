# Complete filesystem and streaming I/O

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work and acceptance

Define open modes, metadata, EOF, partial reads and writes, portable errors and streaming resource ownership in [the file library](../../stdlib/fs.cl). Use the same corpus for supported drivers. Exercise descriptor exhaustion, cancellation during a transfer and a failing consumer in the [filesystem pipeline](stdlib-conformance.md). Verify buffer and descriptor release independently from [native request lowering](native-file-io.md).
