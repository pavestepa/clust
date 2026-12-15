# runtime

This document describes the Foundation 1.0 profile or its implementation. The [language transition](../../docs/language-transition.md) governs new language, std and runtime work.

Implement native allocation, scope cleanup, owner-local continuations and a scalar work-stealing pool. Allocation and destruction preserve the caller's layout and ownership invariants. The historical Tokio concurrency API is separate from application execution.

| Source | Responsibilities or entry points |
| --- | --- |
| [allocation](allocation.rs) | `allocate`, `deallocate`, `insert`, `remove`, `count` |
| [continuation](continuation.rs) | Portable native ready phases, cancellable timers and requests, descendant draining, typed completions and root draining; no Rust Future protocol. |
| [workers](continuation/workers.rs) | Work stealing and completion delivery for verified Send jobs. |
| [io](io.rs) | Automatic platform backend selection; epoll/kqueue/poll readiness completions and shared TCP helpers. |
| [buffered TCP](io/tcp/buffered.rs) | Reusable receive and transmit buffers, retained pipelined input and partial sends. |
| [socket](io/socket.rs) | Private IPv4 socket setup and descriptor-transfer adapters for Clust std. |
| [uring](uring.rs) | Linux owned-buffer completion driver, bounded admission, typed TCP/file results and cancellation drain. |
| [lib](lib.rs) | Trusted Rust primitives for compiler-owned slots. These do not infer ownership. All linked records must stay at stable addresses until unlinked. |
| [tokio_support](tokio_support.rs) | Historical `channel`, `Task`, `drop`, `join`, `cancel` implementation. |

Protocol libraries can register a socket with `IoRequest::wait` and resume on read or write readiness. The library owns the protocol stream. The driver retains a descriptor lease and never consumes protocol bytes. A wakeup is advisory, so a nonblocking protocol operation may request another wait. The [native Todo server](../../performance/todo/async_pg/src/native.rs) shows how a session stays checked out through the final libpq result.

On macOS, the driver batches socket filters with the next kqueue wait. A delivered one-shot filter is rearmed only if that direction still has work. Cancellation retires pending and submitted filters before releasing descriptor ownership. The file worker keeps a persistent wake registration. The readiness driver can defer a nonblocking probe for up to 64 incoming operations while processing short chains. Blocking waits always submit outstanding additions. See the [local socket probe](../../performance/results/2026-12-16/kqueue/README.md).

Further reading: [allocation](allocation/README.md), [tokio_support](tokio_support/README.md).
