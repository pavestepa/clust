# Complete portable text processing

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work and acceptance

Build on [String](../../stdlib/string.cl) and [character operations](../../stdlib/char.cl). Define invalid input, encoding boundaries, partial output and allocation failure. Move portable conversion algorithms into Clust behind a documented output stream. Compare byte sequences for multi-byte input, malformed sequences, empty slices and formatted values in the [public API text processor](stdlib-conformance.md).
