# runtime

This document describes the Foundation 1.0 profile or its implementation. The [language transition](../docs/language-transition.md) governs new language, std and runtime work.

Implement native allocation, scope cleanup, owner-local continuation scheduling, descendant draining and verified scalar work stealing. Allocation and destruction preserve the caller's layout and ownership invariants. Native I/O selects io_uring or epoll on Linux, and kqueue or poll on macOS; task-scoped cancellation preserves unrelated requests and retains kernel resources until completion. The default runtime has no Tokio dependency; the legacy task, channel, actor and mutex implementation requires the explicit `legacy-tokio` feature for historical regression tests and benchmarks.

The [native ABI header](clust/resume.h) declares the C callback and request layout. The [Clust adapter](clust/resume.cl) supports a single dispatch and a borrowed registration through scheduler completion. [Scoped workers](clust/posix.cl), [thread-local storage](clust/thread_local.cl), [atomic words](clust/shared_word.cl) and [monitor and wake queue scopes](clust/sync.cl) are independently testable. The [synchronization contract](../docs/ffi.md#scoped-monitors-and-wake-queues) covers cancellation, draining and teardown. See the [runtime port checkpoints](../docs/native-compiler-checkpoints.md#system-subset-and-runtime-port) for the adoption gates and sanitizer replay.

See the [implementation guide](src/README.md).

## Independent synchronous runtime

The [leaf module](clust/leaf.cl) implements the synchronous portion of the [native ABI](../docs/todo/runtime-in-clust.md#initial-native-abi-inventory). Use one provider per executable. Keep the default Rust archive for continuations, task cancellation and I/O.

From the repository root, build the compiler once, then use the installed compiler, Python 3.9+, Clang, `ar` and `nm` to build the separate archive. Only the comparison needs a matching Rust reference archive.

```sh
cargo build --locked --release -p clust -p clust-runtime
python3 runtime/clust/build_leaf.py
python3 runtime/clust/build_leaf.py --check target/release/libclust_leaf.a
python3 -B runtime/clust/check_leaf.py --sanitizers
```

The [builder](clust/build_leaf.py) rejects indirect and recursive leaf calls before optimization. It checks each member's defined and imported symbols before publishing the archive. The allowed dependency order is the byte-return [ABI adapter](clust/leaf_commit.c), Clust code, then [platform storage and pthread layout](clust/leaf_platform.c). The platform layer supplies a process-wide head slot and an aligned, opaque mutex. It does not own application bytes. Use `--coli-only` for the alternative compiler mode and `-o` to keep a second archive. The [CLI guide](../docs/cli.md#selecting-a-synchronous-runtime) shows both link paths.

- [Worker packets](clust/worker_packet.cl) use zeroed storage of at least one byte. The caller releases the returned allocation with `free`.
- [Text](clust/text.cl) stores a link and the joined UTF-8 bytes together. A release compare-exchange publishes a fully initialized node. A failed join returns null and leaves the existing list intact. The executable calls finish only after all users have stopped. Finish detaches the list with an acquire exchange and frees each node once. A foreign host must supply the same drain boundary.
- [Shared cells](clust/shared_cell.cl) store the strong count, lane count and payload together. One lane uses the [word operations](clust/shared_word.cl). A larger snapshot uses one mutex in the same allocation. Readers and writers hold it across the entire copy or comparison and update. Each owning slot releases exactly one reference. The last drop destroys the mutex before freeing storage. The ABI has no recoverable failure result for shared construction, so allocation failure terminates the process.

The [replay](clust/check_leaf.py) compares the same compiled objects with each provider and checks duplicate symbols, recursion and unexpected dependencies. Optional instrumentation applies ASan and TSan separately to the emitted Clust functions. C code uses ASan with UBSan or TSan. The prebuilt Rust reference is uninstrumented.
