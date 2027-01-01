# runtime

This document describes the Foundation 1.0 profile or its implementation. The [language transition](../docs/language-transition.md) governs new language, std and runtime work.

Implement native allocation, scope cleanup, owner-local continuation scheduling, descendant draining and verified scalar work stealing. Allocation and destruction preserve the caller's layout and ownership invariants. Native I/O selects io_uring or epoll on Linux, and kqueue or poll on macOS; task-scoped cancellation preserves unrelated requests and retains kernel resources until completion. The default runtime has no Tokio dependency; the legacy task, channel, actor and mutex implementation requires the explicit `legacy-tokio` feature for historical regression tests and benchmarks.

The [native ABI header](clust/resume.h) declares the C callback and request layout. The [Clust adapter](clust/resume.cl) supports a single dispatch and a borrowed registration through scheduler completion. [Scoped workers](clust/posix.cl), [thread-local storage](clust/thread_local.cl), [atomic words](clust/shared_word.cl) and [monitor and wake queue scopes](clust/sync.cl) are independently testable. The [synchronization contract](../docs/ffi.md#scoped-monitors-and-wake-queues) covers cancellation, draining and teardown. See the [runtime port checkpoints](../docs/native-compiler-checkpoints.md#system-subset-and-runtime-port) for the adoption gates and sanitizer replay.

See the [implementation guide](src/README.md).

## Console support

Both complete runtime archives include the [POSIX adapter](clust/system.c) for the [console library](../docs/stdlib-console.md). Cargo builds it with Clang and ar on macOS and Linux. The independent builder audits the same source as `system.o`. Each call borrows initialized byte-array storage for the call duration. The generated entry point registers the original argument vector before Clust main when argument access is reachable. These calls are synchronous and do not start a scheduler.

## Network support

Both complete archives include the [nonblocking POSIX socket and resolver adapter](clust/network.c). The [TLS provider](clust/network_tls.h) dynamically loads OpenSSL 3. See [network services](../docs/stdlib-network.md) for build dependencies, buffer ownership, cancellation, deadline and error contracts. The independent builder audits all 13 network exports in `network.o`.

## Extended library support

Both builders include [regular expressions](clust/regex.c), [resource diagnostics](clust/profile.c), [compression](clust/compress.c), [XML](clust/xml.c), [cryptography](clust/crypto.c) and [SQL](clust/sql.c). The independent builder audits each archive member separately. Byte arrays are borrowed for a call. SQLite copies bound inputs and the adapter copies column data before returning. Compiled patterns use the calling thread's locale only for the duration of a regex call. See [provider requirements](../docs/stdlib-extended.md#installation-and-example).

## Native Clust runtime

The [independent builder](clust/build_runtime.py) supplies all eleven v1/v2 entry points plus the v3 I/O and service interfaces. The Rust archive remains the reference and the default pending the [adoption gates](../docs/native-compiler-checkpoints.md#system-subset-and-runtime-port). Both archives can coexist. From the repository root, run the following commands.

```sh
cargo build --locked --release -p clust -p clust-runtime
python3 -B runtime/clust/build_runtime.py
python3 -B runtime/clust/build_runtime.py --check target/release/libclust_native_runtime.a
CLUST_RUNTIME=clust target/release/clust run examples/clust_continuations_resources/main.cl --release
python3 -B runtime/clust/check_runtime.py --sanitizers
```

Only the compiler bootstrap and the reference comparison need Cargo. Building the Clust archive takes an installed compiler, Python 3.9+, Clang, nm, ar and the development headers described above. The builder checks the independent leaf call graph, required exports, duplicate providers, every archive member and its imports. The provider needs libc, POSIX threads and platform calls. It contains no Rust objects. See the [paired measurements](../performance/results/2026-12-29/native-runtime/README.md).

### Ownership and scheduling

- The [scheduler](clust/scheduler.cl) drives a pinned root through a 64-phase FIFO. A [fiber](clust/state.cl) embeds the first two activations. Additional activations form a linked stack. Status 3 releases its frame on pop and status 8 borrows a parent slot. The task result lives outside the activation at a 16-byte boundary. Yield reuses a queue link.
- Spawn publishes a single handle. Join, cancel and drop each consume that right. Completion keeps an unconsumed result alive. A finishing scope waits for cancelled descendants before publishing to its own waiter. [Timers](clust/timers.cl) use a heap ordered by deadline and sequence. Cancellation wakes only affected tasks.
- The [worker pool](clust/workers.cl) assigns packets round-robin. An idle worker takes another lane's last packet. Worker callbacks see private data only. The owner copies the result or replays the fault location once. Separate monitors protect jobs and completions. A worker wakes the readiness driver only when its owner might block on another source.
- The [v3 bridge](clust/io_frame.cl) snapshots arguments before returning from an LLVM resume. Read and write operations have a 4096-byte bound. The [transfer driver](clust/transfers.cl) admits 256 operations. An immediate nonblocking transfer completes within the caller's borrow. Pending requests own a duplicate descriptor, a private buffer and a monotonic token through completion. Cancelling an in-flight write cannot undo bytes already written.
- [Platform bindings](clust/platform.c) translate socket flags, errno, clocks and OS readiness events. Select `CLUST_IO_BACKEND=poll`, `kqueue` on macOS, or `epoll` or `uring` on Linux. Automatic selection prefers kqueue or epoll. The explicit Linux ring uses [mapped kernel layouts](clust/ring.c) and [Clust acquire/release operations](clust/ring.cl). Cancellation acknowledgements and target completions have distinct tokens. Both must arrive before recycling a cancelled packet. A broken live ring is fatal. `CLUST_IO_DIAGNOSTICS=1` prints the actual driver.
- [Service storage](clust/service.cl) owns opaque values under a synchronous release callback. Eight distinct entries promote one 64-key page within a 128 KiB pointer directory and slot budget. Sparse keys remain hashed. Removed hash nodes return to a free list within one backing array. Rehashing compacts nodes without moving the values they point to. Array capacity follows the high-water mark until destruction. Replacement and removal transfer the prior owner to the caller. A buffer callback publishes two lengths only after validating both capacities.

The [host header](clust/native.h) describes the versioned entry points. The [Clust host](clust/file_example.cl) and its [resume export](clust/file_step.cl) are separate objects because their fault conventions differ. The [replay](clust/check_runtime.py) builds both, checks standard library programs with application Rust tools disabled, compares identical objects with the reference and exercises the ring protocol on a deterministic model. The large range and echo fixtures use release LLVM IR with Clang `-O0` to limit compilation time. Runtime code uses `-O3` outside sanitizer runs. The [echo pair](clust/tests/echo_pair.c) substitutes connection setup for a local socket pair. The unmodified TCP program also runs when the host permits a listener. Set `CLUST_TEST_URING=1` on a Linux host with working io_uring to add the kernel tests. The legacy Tokio runtime, the Rust compiler fallback and the Rust benchmark servers remain separate code paths.

## Independent synchronous runtime

The [leaf module](clust/leaf.cl) implements the synchronous portion of the [native ABI](../docs/todo/runtime-in-clust.md#initial-native-abi-inventory). Use one provider per executable. For continuations and task cancellation choose either complete provider above.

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
