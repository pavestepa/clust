# runtime

This document describes the Foundation 1.0 profile or its implementation. The [language transition](../../docs/language-transition.md) governs new language, std and runtime work.

Implement native allocation, scope cleanup, owner-local continuations and a scalar work-stealing pool. Allocation and destruction preserve the caller's layout and ownership invariants. The historical Tokio concurrency API is separate from application execution.

| Source | Responsibilities or entry points |
| --- | --- |
| [allocation](allocation.rs) | `allocate`, `deallocate`, `insert`, `remove`, `count` |
| [continuation](continuation.rs) | Portable native ready phases, cancellable timers and requests, descendant draining, typed completions and root draining; no Rust Future protocol. |
| [workers](continuation/workers.rs) | Work stealing and completion delivery for verified Send jobs. |
| [io](io.rs) | Automatic platform backend selection; epoll/kqueue/poll readiness completions and shared TCP helpers. |
| [socket](io/socket.rs) | Private IPv4 socket setup and descriptor-transfer adapters for Clust std. |
| [uring](uring.rs) | Linux owned-buffer completion driver, bounded admission, typed TCP/file results and cancellation drain. |
| [lib](lib.rs) | Trusted Rust primitives for compiler-owned slots. These do not infer ownership. All linked records must stay at stable addresses until unlinked. |
| [tokio_support](tokio_support.rs) | Historical `channel`, `Task`, `drop`, `join`, `cancel` implementation. |

Further reading: [allocation](allocation/README.md), [tokio_support](tokio_support/README.md).
