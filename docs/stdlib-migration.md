# Standard library migration inventory

This inventory tracks the native bootstrap boundary for the [standard library release gate](language-transition.md#standard-library-release-gate). Clust programs do not import the compiler's implementation languages or dependencies. The source algorithm and public API should be Clust; platform-specific operations may remain explicit foreign ABI calls.

Application code uses `string` and `Array<T>`. The bundled library also exposes the owned UTF-8 builder `String` and uses `Vec<T>` for growable array storage. See the [foundation API and contracts](../stdlib/README.md#standard-library-foundations) and the [native compiler direction](language-transition.md#native-compiler-direction).

## Existing bundled modules

| Module | Clust implementation | Remaining bootstrap dependency | Task and verification |
| --- | --- | --- | --- |
| `core.option` | Presence checks, eager and lazy fallback, map, chaining and filter | None beyond the compiler's enum lowering | [Option combinators and cleanup](todo/result-operations.md) |
| `core.result` | Status checks, success and error mapping, chaining and fallback | None beyond the compiler's enum lowering | [Error propagation](todo/result-operations.md) |
| `core.math` | Integer limits, min, max, clamp, absolute value and powers | Scalar compiler operations and system libm for f64 rounding and square root | [Numeric contracts](todo/numeric-library.md) |
| `core.vec` | Growth, indexing, insertion, removal, reversal, extension and retention | Compiler-owned `core.storage` and `core.intrinsic` allocation, moves, native slot swap and drop operations | [Storage policy](todo/portable-collections.md) |
| `core.string` | UTF-8 bytes, character encoding, search, replacement, trimming and splitting | `Vec<u8>`, scalar output and byte output | [Unicode and output](todo/text-library.md) |
| `core.char` | Unicode scalar validation | Scalar conversion primitive | [Text](todo/text-library.md) |
| `core.bytes` | Byte range copies, scans, fills and comparisons | Array storage and optional PURO lowering | [Byte tests](../cli/tests/commands/puro_bytes.rs) |
| `core.memory` | Native aligned buffers and slot ownership | POSIX allocation, byte operations and native layout support | [Storage contracts](ffi.md#owned-storage) |
| `core.error` | Error code and message contract | Interface dispatch and immutable text | [Errors](../cli/tests/fixtures/stdlib/numbers.cl) |
| `core.fmt`, `core.strconv` | Display, positional templates and decimal integer conversions | Owned string operations and runtime text concatenation | [Formatting](../cli/tests/fixtures/stdlib/text.cl) |
| `core.cmp`, `core.hash` | Equality, total order and deterministic key hashes | Scalar operations | [Key contracts](../cli/tests/fixtures/stdlib/collections.cl) |
| `core.map`, `core.set` | Insertion-ordered maps and sets with explicit key callbacks | Array storage including immutable text descriptors | [Collections](../cli/tests/fixtures/stdlib/collections.cl) |
| `core.sort`, `core.iter` | Stable merge sort, lower-bound search and eager ordered array operations | Array storage and function values | [Array tests](../cli/tests/fixtures/stdlib/vector.cl) |
| `core.http` | HTTP/1.1 framing, streamed requests and responses, bounded concurrency and shutdown | Streams, timers and linked tasks | [HTTP tests](../cli/tests/commands/stdlib_network.rs) |
| `core.json`, `core.url` | Whole-document validation, value construction and projection, HTTP URLs, percent encoding and form parameters | Byte arrays, UTF-8 conversion and IP literal validation | [Format tests](../cli/tests/fixtures/stdlib/documents.cl) |
| `core.weak` | Weak identity handle and callback wrapper | Compiler-managed generation registry and drop integration | [Scoped identity](todo/inherited-weak-identity.md) |
| `core.utf8`, `core.path` | Checked byte ranges, scalar decoding and lexical POSIX paths | Array storage and scalar conversion | [Files and text](stdlib-console.md#files-paths-and-text) |
| `core.io` | Standard streams, sequential handles, buffering, retries and cleanup | Synchronous POSIX descriptor calls | [Streams](stdlib-console.md#streams-and-buffers) |
| `core.fs` | Whole files, text, directory enumeration, metadata and positional transfers | POSIX filesystem calls, C streams and native file requests | [Filesystem tests](../cli/tests/fixtures/stdlib/system.cl) |
| `core.env`, `core.process` | Argument validation, environment lookup, working directory and child exit handling | Generated main receives argv when requested. POSIX spawn and wait | [Process tests](../cli/tests/fixtures/stdlib/process.cl) |
| `core.time` | Durations, monotonic and wall time, timer rounding and yield | POSIX clocks and native continuation scheduler | [Clock tests](../cli/tests/fixtures/stdlib/clocks.cl) and [timer cancellation](../cli/tests/fixtures/stdlib/sleep.cl) |
| `core.log`, `core.testing` | Per-logger thresholds, assertions, named checks and exit status | Standard error and ordinary fault handling | [Diagnostics](stdlib-console.md#time-diagnostics-and-testing) |
| `core.net` | Address ownership, DNS waits and fallback, TCP and Unix streams, UDP and Unix datagrams, deadlines and cleanup | Linux and macOS nonblocking POSIX adapter and system resolver. Legacy IPv4 uses native scheduler requests | [Socket tests](../cli/tests/fixtures/stdlib/network.cl) |
| `core.tls` | Client and server upgrades, connection and handshake lifetime | OpenSSL 3 through the [provider adapter](../runtime/clust/network_tls.h) on Linux and macOS | [TLS configuration](stdlib-network.md#tls-configuration) |
| `core.regex` | Compiled pattern ownership, match groups, UTF-8 cursor and replacement rules | System POSIX ERE with a thread-local UTF-8 locale | [Pattern tests](../cli/tests/fixtures/stdlib/formats.cl) |
| `core.csv`, `core.template` | CSV records and quoting, compiled template sections, JSON selection, output limits and escaping | Clust arrays, strings and JSON values | [Format tests](../cli/tests/fixtures/stdlib/formats.cl) |
| `core.xml` | Event model, attribute ownership, text escaping and document encoding | Expat parser with DTD rejection and depth limit | [XML events](stdlib-extended.md#xml) |
| `core.compress` | Format and level selection, output growth and size limits | zlib for gzip, zlib and raw DEFLATE | [External stream tests](../cli/tests/fixtures/stdlib/compression.cl) |
| `core.calendar` | Gregorian arithmetic, RFC 3339, TZif tables, future transitions and local time resolution | System zoneinfo files and wall clock | [Calendar tests](../cli/tests/fixtures/stdlib/calendar.cl) |
| `core.crypto` | Checked byte interfaces, key and envelope lengths and explicit provider failures | OpenSSL 3 provider | [Interoperability tests](../cli/tests/fixtures/stdlib/crypto.cl) |
| `core.sql` | Resource ownership, typed values, prepared statements and transaction cleanup | Dynamically loaded SQLite 3 | [SQL tests](../cli/tests/fixtures/stdlib/sql.cl) |
| `core.profile` | Named intervals, CPU deltas and JSON diagnostic reports | Monotonic time, getpid and getrusage | [Process tests](../cli/tests/fixtures/stdlib/profile.cl) |
| `core.sync` | Typed bounded queues, endpoints, selection, scoped locks and atomic cells | Private vector transfer, POSIX mutex and C11 atomics | [Channel](../cli/tests/fixtures/stdlib/channels.cl) and [lock tests](../cli/tests/fixtures/stdlib/locks.cl) |
| `core.task` | Timeouts, monotonic deadlines, two-task selection and bounded work groups | Owner-local readiness and cancellation, timers and atomics | [Timed waits](../cli/tests/fixtures/stdlib/tasks.cl) and [group cleanup](../cli/tests/fixtures/stdlib/group_cleanup.cl) |
| `Task<T>` | Source-visible built-in owner, readiness, join, cancellation and descendant draining | MIR suspension lowering and native scheduler | [Owned results](todo/resource-task-results.md) |

The [behavior revision](semantics/behavior.md#shared-t) withdrew the earlier Cell proposal. See [shared state](todo/shared-state.md) and [lexical task groups](todo/task-groups.md) for the corresponding work.

The private storage modules are embedded in `compiler/rust/frontend/src/intrinsic.cl` and `compiler/rust/frontend/src/storage.cl`. Intrinsics are compiler capabilities, not foreign functions available to application source. Each remaining compiler primitive must have an explicit lifetime, failure and cleanup contract.

## Runtime and foreign boundaries

| Component | Present consumer | Removal or retention gate |
| --- | --- | --- |
| `runtime/src/continuation.rs` and workers | Generated native async programs | Keep the scheduler boundary until Clust can represent pinned frames, driver callbacks, cancellation and movable captures. Port platform-independent policy after conformance and performance validation. |
| `runtime/src/io` and `runtime/src/uring` | Native completion and readiness drivers | Preserve owned descriptor leases and buffers. Keep platform ABI calls; replace portable request policy with Clust when the necessary unsafe, layout and synchronization contracts are available. |
| `rustix`, `io-uring` | Compiler-owned platform binding implementation | Audit each native call and replace with explicit ABI or audited minimal platform shim only when equivalent cancellation, error and layout tests pass. |
| `cli/src/interop` and `cli/src/async_program.rs` | Historical mixed-language and Tokio regression runner | No new public consumer. The importer and its Rust parsing dependencies are absent from the default CLI build. Remove the opt-in source and dependencies after the std migration gate. |
| `runtime/src/tokio_support.rs`, Tokio | Historical compatibility tests and performance comparison | Retire the implementation after native structured tasks, channels, mutexes and actor conformance are complete; retain benchmark evidence. |
| [Synchronous adapter](../runtime/clust/system.c) | Both complete runtime archives | Keep POSIX handles, argv and errno translation behind the versioned byte-array ABI. Verify the [same public programs](../cli/tests/commands/stdlib_system.rs) with both compilers. |
| C ABI imports in `core.fs` | Bundled std platform calls | Retain or replace with documented platform ABI calls. They are intentionally foreign; they are not Rust source integration. |

The Rust compiler implementation, source generator and build tooling are not standard-library dependencies exposed to applications. Removing Rust as a compiler implementation language is not a delivery requirement of this transition.

## Missing public standard-library modules

See the [library task index](todo/README.md#standard-library-migration), [collection semantics](todo/collection-semantics.md), [shared state](todo/shared-state.md), [channels](todo/channels.md) and [task groups](todo/task-groups.md). The [public API conformance programs](todo/stdlib-conformance.md) determine when [legacy adapters](todo/legacy-adapters.md) can be retired. The bounded file and TCP examples cover only part of the release gate.
