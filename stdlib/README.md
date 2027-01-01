# stdlib

Normative sources, in order of precedence: [SPEC.md](../SPEC.md), the [language transition](../docs/language-transition.md); current plan and status: [native compiler checkpoints](../docs/native-compiler-checkpoints.md). This document refines them for its topic.

## Migration contract

Keep temporary Rust adapters private to the bundled library. Track each adapter until a Clust implementation passes API, ownership, cancellation and portability tests. See the [standard library release gate](../docs/language-transition.md#standard-library-release-gate) and [migration inventory](../docs/stdlib-migration.md).

Bundled modules are Clust sources. The frontend resolves core paths to these modules, and the checker validates calls with ordinary storage and ownership rules. Option, Result, String, Vec and Weak form the core library surface. `core.math` provides integer helpers, `core.time` provides native suspension wrappers, `core.fs` provides owned POSIX files, and `core.net` provides owned IPv4 TCP sockets. Native [`core.memory`](../docs/ffi.md#native-record-pointers-and-storage) supplies POSIX allocation, byte operations, `PlainBuffer<T: Plain>` and [`OwnedSlots<T>`](../docs/ffi.md#owned-storage) for elements with destructors. Native `Task<T>` handles currently support plain-data results and descendant draining. The private compiler-owned storage and I/O requests are not public FFI interfaces. Broader network and platform support, channels and other general-purpose facilities remain release-gate work.

`core.fs.open(path)` opens a read-only file, `open_update(path)` opens an existing read/write file without truncation, and `create(path)` creates or truncates a read/write file. `read_at(offset)` returns the actual byte count and initialized 4096-byte buffer; `write_at(offset, data, count)` returns the number accepted. `write_range_at` selects a validated subrange of the original buffer. `write_all_at` retries short writes until the entire requested prefix is accepted, returning an error on no progress or an overflowing offset. Writes are not transactional or a durability guarantee. Invalid paths and failed opens return an error. Cancellation retains the private descriptor lease and buffer until completion.

`core.net.listen(address, port)` binds an IPv4 listener; port zero requests an ephemeral port. `local_port()` returns the bound listener port. `accept()` and `connect(address, port)` return uniquely owned sockets. `receive(count)` returns the actual count and initialized 4096-byte buffer, with zero indicating EOF for positive requests. `receive_exact(count)` retries partial reads and rejects premature EOF. `send_range` returns the accepted byte count; `send_all` retries short writes. These APIs require Linux or macOS; they use task-scoped cancellation, preserve in-flight resources until completion, and never expose a raw descriptor. Partial writes before cancellation are not rolled back. Errors are negative platform status codes or `-1` for invalid state/no progress. See [TCP echo](../examples/tcp_echo/main.cl).

## Byte arrays

[core.bytes](bytes.cl) provides `match_text`, `push_text`, `append_zeros`, `append_range` and `copy_range`. Numeric offsets and counts are byte units. A copy overwrites initialized bytes without changing length. An append can grow the vector. Invalid ranges fail before copying. The ordinary bodies define behavior even when PURO is disabled. Optimized code can use a guarded comparison, fill or move.

## Experimental HTTP and JSON helpers

[core.http](http.cl) operates on byte arrays. It provides bounded decimal and field parsing, ASCII token comparisons, response head construction and HTTP/1.1 Content-Length framing. Pass a complete header including its final empty line to `body_length`. Use `body_length_prefix(data, used, limit)` when the header occupies only the first `used` initialized bytes of a reusable buffer. A result above the supplied limit means the caller must discard the connection. The header must include Host. Transfer-Encoding and duplicate lengths are rejected.

[core.json](json.cl) validates UTF-8 string tokens including escapes and surrogate pairs. `member` locates the value after a literal key in a single-member object. Validate the value, then call `object_end` to reject extra fields or trailing bytes. The [Todo example](../performance/todo/clust/main.cl) copies a validated token into longer-lived storage before reusing its request buffer. General JSON documents, streaming bodies and HTTP chunked transfer are outside this subset.
