# runtime

This document describes the Foundation 1.0 profile or its implementation. The [language transition](../docs/language-transition.md) governs new language, std and runtime work.

Implement native allocation, scope cleanup, owner-local continuation scheduling, descendant draining and verified scalar work stealing. Allocation and destruction preserve the caller's layout and ownership invariants. Native I/O selects io_uring or epoll on Linux, and kqueue or poll on macOS; task-scoped cancellation preserves unrelated requests and retains kernel resources until completion. The default runtime has no Tokio dependency; the legacy task, channel, actor and mutex implementation requires the explicit `legacy-tokio` feature for historical regression tests and benchmarks.

The [native ABI header](clust/resume.h) declares the C callback and request layout. The [Clust adapter](clust/resume.cl) supports a single dispatch and a borrowed registration through scheduler completion. [Scoped workers](clust/posix.cl), [thread-local storage](clust/thread_local.cl), [atomic words](clust/shared_word.cl) and [monitor and wake queue scopes](clust/sync.cl) are independently testable. The [synchronization contract](../docs/ffi.md#scoped-monitors-and-wake-queues) covers cancellation, draining and teardown. See the [runtime port checkpoints](../docs/native-compiler-checkpoints.md#system-subset-and-runtime-port) for the adoption gates and sanitizer replay.

See the [implementation guide](src/README.md).
