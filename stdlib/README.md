# stdlib

Normative sources, in order of precedence: [SPEC.md](../SPEC.md), the [language transition](../docs/language-transition.md); current plan and status: [native compiler checkpoints](../docs/native-compiler-checkpoints.md). This document refines them for its topic.

## Migration contract

Keep temporary Rust adapters private to the bundled library. Track each adapter until a Clust implementation passes API, ownership, cancellation and portability tests. See the [standard library release gate](../docs/language-transition.md#standard-library-release-gate) and [migration inventory](../docs/stdlib-migration.md).

Bundled modules are Clust sources. The frontend resolves core paths to these modules, and the checker validates calls with ordinary storage and ownership rules. Option, Result, String, Vec and Weak form the core library surface. `core.math` provides integer helpers, `core.time` provides native suspension wrappers, `core.fs` provides owned POSIX files, and `core.net` provides owned IP and Unix sockets. Native [`core.memory`](../docs/ffi.md#native-record-pointers-and-storage) supplies POSIX allocation, byte operations, `PlainBuffer<T: Plain>` and [`OwnedSlots<T>`](../docs/ffi.md#owned-storage) for elements with destructors. Native `Task<T>` handles currently support plain-data results and descendant draining. The private compiler-owned storage and I/O requests are not public FFI interfaces. The network adapters support Linux and macOS.

`core.fs.open(path)` opens a read-only file, `open_update(path)` opens an existing read/write file without truncation, and `create(path)` creates or truncates a read/write file. `read_at(offset)` returns the actual byte count and initialized 4096-byte buffer; `write_at(offset, data, count)` returns the number accepted. `write_range_at` selects a validated subrange of the original buffer. `write_all_at` retries short writes until the entire requested prefix is accepted, returning an error on no progress or an overflowing offset. Writes are not transactional or a durability guarantee. Invalid paths and failed opens return an error. Cancellation retains the private descriptor lease and buffer until completion.

`core.net.listen(address, port)` binds an IPv4 listener; port zero requests an ephemeral port. `local_port()` returns the bound listener port. `accept()` and `connect(address, port)` return uniquely owned sockets. `receive(count)` returns the actual count and initialized 4096-byte buffer, with zero indicating EOF for positive requests. `receive_exact(count)` retries partial reads and rejects premature EOF. `send_range` returns the accepted byte count; `send_all` retries short writes. These APIs require Linux or macOS; they use task-scoped cancellation, preserve in-flight resources until completion, and never expose a raw descriptor. Partial writes before cancellation are not rolled back. Errors are negative platform status codes or `-1` for invalid state/no progress. See [TCP echo](../examples/tcp_echo/main.cl).

## Concurrency

The [concurrency guide](../docs/stdlib-concurrency.md) covers bounded channels, sender and receiver ownership, scoped locks, sequentially consistent atomics, task groups with a concurrency limit, timed waits and selection. Use `core.sync` for communication and synchronization, `core.task` for structured waits and `core.time` for the monotonic clock. The complete runtime archives on Linux and macOS provide the private synchronization ABI.

## Console applications

The [console API guide](../docs/stdlib-console.md) covers synchronous `core.io` streams and buffers, `core.fs` file and directory operations, POSIX paths, checked UTF-8 conversion, arguments, environment variables, child processes, clocks, durations, testing and logging. Use the complete runtime archive on Linux or macOS. The [four command-line examples](../examples/README.md#console-programs) run with either compiler.

## Standard library foundations

Use the bundled modules directly. The [executable examples](../cli/tests/fixtures/stdlib) cover both compiler drivers. These functions are synchronous and use the ordinary Clust ownership and fault rules. Allocation failure, an invalid array index and checked arithmetic overflow are faults. Parsing and template errors are recoverable values.

```cl
use core.cmp.equal_str;
use core.hash.hash_str;
use core.map.Map;
use core.option.unwrap_or;
use core.sort.sort;

fn main(): i32 {
    var counts = Map<str, i32>.new(hash_str, equal_str);
    counts.insert("red", 3);
    counts.insert("blue", 1);
    let old = counts.insert("red", 4);
    assert(unwrap_or(old, 0) == 3);
    var values = counts.values();
    sort(values);
    assert(values[0] == 1 && values[1] == 4);
    return 0;
}
```

### Options, results and errors

- [core.option](option.cl) provides `is_some`, `is_none`, `unwrap_or`, `unwrap_or_else`, `map<T, U>`, `and_then<T, U>` and `filter<T: Copy>`. Only `None` calls the lazy fallback. Only `Some` runs a transformation or predicate.
- [core.result](result.cl) provides `is_ok`, `is_err`, `unwrap_or`, `map<T, E, U>`, `map_err<T, E, F>` and `and_then<T, E, U>`. Only `map_err` transforms errors. Use a qualified call such as `core.result.map<i32, i32, i32>(value, twice)` to disambiguate imports and supply callback types.
- [core.error](error.cl) defines `Error` with `code(): i32` and `message(): str`. `Failure.new(code, message)` implements it. Codes are local to the operation. Use `describe(error)` for the message.

### Text, formatting and numbers

- [core.string](string.cl) provides `find`, `contains`, `trim`, `split` and `replace` for application strings. The owned `String` supports these as methods, plus `starts_with` and `ends_with`. Patterns are literal UTF-8. `find` returns an optional byte offset. `trim` removes ASCII whitespace (9–13 and 32) and preserves the input type. `split` returns an array of independent owned strings including empty fields. `replace` returns an owned string. Matches are leftmost and non-overlapping. Empty patterns match every scalar boundary, including the ends.
- [core.strconv](strconv.cl) provides `parse_i32`, `parse_u32`, `parse_i64`, `parse_u64` and matching `format_*` functions. Parsing accepts decimal ASCII digits, optional leading `+` and signed `-`. No implicit trimming. Error codes 1, 2 and 3 mean missing digits, invalid digit and overflow respectively, even in wrapping builds. Formatting returns immutable text.
- [core.fmt](fmt.cl) offers `display<T: Display>(value)` and `format(template, args)`. Implement `display(self): str` on a user type. Supply an `Array<String>` of rendered arguments. Each `{}` consumes one value in order. Write `{{` or `}}` for literal braces. The result is `Result<String, Failure>`. Codes 1, 2 and 3 mean unmatched brace, missing argument and unused argument.
- [core.math](math.cl) includes `min`, `max`, `clamp`, `abs` and `pow(i32, u32)` for signed 32-bit integers. Exponent zero yields one. Overflow, including `abs(I32_MIN)`, follows the compilation mode. The module exports signed 32/64-bit limits and unsigned maxima. The system math library supplies `sqrt`, `round` (ties away from zero), `floor` and `ceil` on `f64`.

### Arrays and collections

- [Array](vec.cl) supports `is_empty`, `insert(index, value)` through the end, `remove(index)` returning `None` outside the array, `swap` and `reverse`. These operations transfer elements without cloning. `extend(other)` clones the source elements. `contains(value, equal)` and stable `retain(keep)` call predicates on copies.
- [core.iter](iter.cl) provides eager `map`, `filter`, `fold` and short-circuiting `any` and `all` over arrays. Inputs are visited left to right. Elements and fold accumulators must support `Copy`.
- [core.cmp](cmp.cl) and [core.hash](hash.cl) define `Eq<T>`, `Ord<T>` and `Hash`. Collections take named callbacks. Use `equal_*`, `compare_*` and `hash_*` for `i32`, `usize` and `str`, or supply application functions. A comparator returns a negative number, zero or a positive number. Equal keys must have identical hashes. Callbacks must be deterministic and consistent for the collection's lifetime. The supplied hashes are intended for trusted keys.
- [Map<K, V>](map.cl) and [Set<T>](set.cl) take `(hash, equal)` at construction and require copyable elements supported by array storage. Both offer `len`, `is_empty`, `contains`, `insert`, `remove` and `values`. Maps also offer `get` and `keys`. Lookup returns an option. Map mutations return the previous value if present. Set mutations return whether membership changed. Snapshots preserve insertion order and replacements keep the old position. Open addressing gives expected constant-time lookup and amortized insertion with well-distributed hashes. Removal rebuilds the index in insertion order. Set `union` and `intersection` require compatible equality policies.
- [core.sort](sort.cl) provides stable `sort` and first-match `binary_search` on `Array<i32>`. Use `sort_by<T: Copy>` and `binary_search_by<T: Copy>` with the same comparator for other types. Sorting uses O(n log n) comparisons and O(n) auxiliary space. Searching sorted input takes O(log n) comparisons and returns `Option<usize>`.

## Byte arrays

[core.bytes](bytes.cl) provides `match_text`, `push_text`, `append_zeros`, `append_range` and `copy_range`. Numeric offsets and counts are byte units. A copy overwrites initialized bytes without changing length. An append can grow the vector. Invalid ranges fail before copying. The ordinary bodies define behavior even when PURO is disabled. Optimized code can use a guarded comparison, fill or move.

## Networking, HTTP and JSON

See the [networking guide](../docs/stdlib-network.md) for addresses, asynchronous DNS, TCP and Unix streams, datagrams, deadlines, TLS through OpenSSL 3, HTTP/1.1 clients and servers, URL parameters and JSON values. The [REST server](../examples/rest_api/server.cl) demonstrates concurrent request handlers, body limits and graceful shutdown. The original IPv4 API above remains available.

### Low-level framing helpers

[core.http](http.cl) operates on byte arrays. It provides bounded decimal and field parsing, ASCII token comparisons, response head construction and HTTP/1.1 Content-Length framing. Pass a complete header including its final empty line to `body_length`. Use `body_length_prefix(data, used, limit)` when the header occupies only the first `used` initialized bytes of a reusable buffer. A result above the supplied limit means the caller must discard the connection. The header must include Host. Transfer-Encoding and duplicate lengths are rejected.

[core.json](json.cl) validates UTF-8 string tokens including escapes and surrogate pairs. `member` locates the value after a literal key in a single-member object. Validate the value, then call `object_end` to reject extra fields or trailing bytes. The [Todo example](../performance/todo/clust/main.cl) copies a validated token into longer-lived storage before reusing its request buffer. Use `decode` for complete JSON documents and `core.http.Connection` for streaming and chunked transfer.

## Data processing and diagnostics

The [extended library guide](../docs/stdlib-extended.md) covers POSIX regular expressions, gzip, zlib, raw DEFLATE, CSV records, XML events, JSON-backed text and HTML templates, Gregorian dates, IANA time zones, cryptographic operations through OpenSSL 3, prepared SQLite statements, transactions and process profiling. See the [report example](../examples/data_report/report.cl) for an end-to-end application.
