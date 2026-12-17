# Lower owned file requests to native frames

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Reproduce the aggregate-element diagnostic in [file_read](../../examples/file_read/main.cl) and [file_write](../../examples/file_write/main.cl). Trace the private byte pointer and count in the read result through [frame lowering](../../compiler/src/llvm/ir_frames.cl) and the [driver](../../runtime/src/io.rs). Bind submitted buffers and descriptors to the terminal completion. Handle offset, EOF, short transfer, request failure and cancellation before and after submission.

## Acceptance

Run the standard file cases from [native_continuations.rs](../../cli/tests/commands/native_continuations.rs) with application Rust tools unavailable. Check returned counts and bytes, write offsets, original errors, closure of the descriptor and a single release of every buffer. Convert both examples to positive native regressions.
