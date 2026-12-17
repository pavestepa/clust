# Validate native I/O drivers on their target systems

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Follow the [driver contract](../language-transition.md#async-driver-selection). Record detected capabilities, selected backend and reason for fallback. Run [kernel integration cases](../../runtime/tests/uring.rs) and TCP benchmarks on a permitted Linux io_uring host. Repeat with the ring unavailable to exercise epoll. Verify kqueue and poll on macOS and track IOCP separately for Windows.

## Acceptance

Compare file and socket results, short operations, would-block retries, queue saturation, owned buffers and descriptor release when cancellation races completion. Run [readiness tests](../../runtime/tests/readiness.rs) and the TCP CLI tests on a host that permits loopback. Report blocked, skipped and executed cases separately.
