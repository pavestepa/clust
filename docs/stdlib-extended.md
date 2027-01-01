# Extended standard library

The nine modules below use the same public APIs with both compilers and both complete runtime archives on Linux and macOS. Fallible operations return `Result<T, i32>`. Host I/O, SQL, codecs and provider calls in this group are synchronous.

## Installation and example

The runtime build needs the C headers for zlib, Expat and SQLite. They are in the macOS SDK. On Debian or Ubuntu install `zlib1g-dev`, `libexpat1-dev`, `libsqlite3-dev` and `tzdata`. For cryptography install OpenSSL 3 development files and pkg-config before building. On macOS use Homebrew's `openssl@3` and point `PKG_CONFIG_PATH` at its pkg-config directory if needed. The [runtime adapters](../runtime/clust/provider.h) use installed header types and resolve the shared libraries on first use. A missing provider reports `-32`. If OpenSSL 3 headers are missing during compilation, the crypto adapter reports that status even when a shared library is later installed. Rebuild the runtime after installing the headers.

Try the [event report](../examples/data_report/report.cl) from the repository root.

```sh
cargo build --locked --release -p clust -p clust-runtime
target/release/clust build examples/data_report/report.cl -o target/report
target/report examples/data_report/events.csv target/report.html.gz
gzip -cd target/report.html.gz
```

Each input record contains an RFC 3339 timestamp, an operation and a category. The example validates the first two fields, binds all three to a prepared statement in an in-memory SQLite database and groups events by category and operation. It renders HTML, writes gzip bytes and prints process counters and three timing samples as JSON. No database server is needed.

## Text and documents

### Regular expressions

[core.regex](../stdlib/regex.cl) wraps POSIX extended regular expressions with a thread-local UTF-8 locale. `compile(pattern)` and `compile_case(pattern, ignore_case)` return a reusable `Regex`. Patterns cannot contain NUL and support at most 32 capturing groups. `matches(input)` tests for a match anywhere. Use anchors for full-string validation. `find(input, start)` takes a UTF-8 byte boundary. It reports `NO_MATCH` when absent. A match exposes half-open byte offsets `start` and `end`. Group zero contains the whole match. An unmatched optional group reports `NO_MATCH`, distinct from a participating empty group.

`find_all(input)` returns nonoverlapping matches. A zero-width match advances by one Unicode scalar and can match at the end. `replace_all(input, replacement)` expands `$0` through `$9` and `$$`. The latter writes a literal dollar sign. The [adapter](../runtime/clust/regex.c) uses the system regex implementation. It does not impose a time budget on a pattern.

### CSV

[core.csv](../stdlib/csv.cl) provides `parse(text, separator)` and `format(rows, separator)`. Use byte 44 for commas or 9 for tabs. Separators must be nonzero ASCII other than quote, CR or LF. Construct a `Record` from an array of strings and read its fields with `len()` and `field(i)`. `record.write(out, separator)` appends one CRLF-terminated row to a mutable byte array.

For record-by-record consumption use `Reader.new(bytes, separator)` with a complete input buffer, then call `next()` until `done()`. On malformed input `offset()` remains at the start of the failed record. Fields may contain doubled quotes and quoted newlines. The reader accepts LF, CRLF and a final record without a line ending. A blank line is a single empty field. Field counts may vary between rows.

### XML

[core.xml](../stdlib/xml.cl) accepts UTF-8 via `parse(text)` or `decode_bytes(bytes)`. The [Expat adapter](../runtime/clust/xml.c) rejects document type declarations and stops at 128 nested elements. It resolves numeric and predefined character references. Names retain literal prefixes. Namespace resolution, comments, processing instructions and CDATA boundaries are outside the event model.

`Event.kind` is `START`, `END` or `TEXT`. The `value` is the element name or the decoded character data. Use `len()`, `name(index)` and `attribute(key)` on opening tags. Construct output using `Event.new(kind, value)` and `add(key, value)`. `encode(events)` escapes text and attributes and verifies the entire generated document. An empty element round-trips as a start and end pair.

### Templates

[core.template](../stdlib/template.cl) compiles a template string once. Call `template.render(value, html, limit)` with a [JSON value](stdlib-network.md#json-documents), an escaping flag and an output byte limit. Templates support at most 64 levels of nesting.

| Syntax | Effect |
| --- | --- |
| `{{user.name}}` | Look up a field using a dotted path in the current value. Missing interpolation returns `MISSING`. |
| `{{.}}` | Interpolate the current value. Strings use their decoded text. Other values use JSON spelling. |
| `{{#items}}...{{/items}}` | Iterate arrays, enter nonempty values, or retain the current context for Boolean true. |
| `{{^items}}...{{/items}}` | Render for missing, null, false, an empty string or an empty array. |
| `{{! note}}` | Omit a comment. |

With `html = true` substitutions escape ampersand, angle brackets and both quotes. Literal template text is trusted. Use this mode for HTML text. Scripts, styles and URL validation require context-specific handling. See [format tests](../cli/tests/fixtures/stdlib/formats.cl).

## Dates and time zones

[core.calendar](../stdlib/calendar.cl) uses the proleptic Gregorian calendar for years 1 through 9999. `DateTime.new(year, month, day, hour, minute, second, nanos, offset)` stores a civil time with an offset in seconds east of UTC. Check `valid()` after direct construction. `unix_seconds()` returns signed Unix seconds. `weekday()` uses Sunday zero and returns -1 for invalid dates. `from_unix(seconds, nanos, offset)` also handles negative timestamps.

`parse(text)` accepts [RFC 3339](https://www.rfc-editor.org/rfc/rfc3339.html) timestamps with a required offset and up to nine fractional digits. Leap seconds are unsupported. Both zero-offset spellings normalize to UTC. `rfc3339()` trims trailing fractional zeros and rejects offsets that cannot be represented in whole minutes.

Use `fixed(offset)` or `load_zone(name)` to get an owned `Zone`. Named zones read [TZif](https://www.rfc-editor.org/rfc/rfc9636.html) v2 through v4 files from `/usr/share/zoneinfo` without changing the process environment. The decoder uses 64-bit transitions and fixed or month/week/day POSIX footer rules for future dates. Leap-second tables and other footer forms report `INVALID_ZONE`. UTC needs no files.

- `zone.now()` converts the system clock. `zone.at(seconds, nanos)` uses the actual offset at an instant.
- `zone.local(wall, prefer_late)` interprets the civil fields in the zone, ignoring the previous offset. A skipped local time reports `NONEXISTENT_TIME`. For an ambiguous time choose the earlier or later instant with the flag.

The [calendar fixture](../cli/tests/fixtures/stdlib/calendar.cl) checks leap years, the epoch, negative timestamps, transitions in both hemispheres and a 45-minute offset. Run `python3 -B runtime/clust/check_zones.py` to compare nine instants per installed zone with Python using the same files.

## Binary data

[core.compress](../stdlib/compress.cl) exposes `encode(bytes, format, level)` and `decode(bytes, format, limit)`. Select `GZIP`, `ZLIB` or raw `DEFLATE`. Levels run from 0 to 9, with -1 for the provider default. `gzip(bytes)` and `gunzip(bytes, limit)` are shortcuts. Bounded decoding checks the combined size of all concatenated gzip members. It reports `TOO_LARGE` for overflow and `CORRUPT` for malformed, incomplete or trailing data. The [zlib adapter](../runtime/clust/compress.c) uses whole input buffers and grows the destination up to the caller's limit plus one sentinel byte. Inputs and outputs are limited to 32-bit sizes. See [codec tests](../cli/tests/fixtures/stdlib/compression.cl) and the [zlib manual](https://zlib.net/manual.html).

[core.crypto](../stdlib/crypto.cl) delegates operations to [OpenSSL 3](../runtime/clust/crypto.c). All arguments and results are byte arrays.

| Operation | Contract |
| --- | --- |
| `random_bytes(count)` | Generate bytes through [RAND_bytes](https://docs.openssl.org/3.0/man3/RAND_bytes/). |
| `sha256(data)`, `sha512(data)` | Return 32 or 64 digest bytes. |
| `hmac_sha256(key, data)` | Compute a 32-byte tag with [EVP_MAC](https://docs.openssl.org/3.0/man3/EVP_MAC/). |
| `equal(left, right)` | Compare equal-length inputs through [CRYPTO_memcmp](https://docs.openssl.org/3.0/man3/CRYPTO_memcmp/). Different lengths return false. |
| `seal(key, data, aad)` | Use [AES-256-GCM through EVP](https://docs.openssl.org/3.0/man3/EVP_EncryptInit/) with a 32-byte key. Return a fresh 12-byte random nonce, ciphertext and 16-byte tag in that order. |
| `open(key, packet, aad)` | Verify both ciphertext and associated data before returning plaintext. A failed authentication reports `AUTH_FAILED`. |

Associated data must be supplied separately on both calls. The adapter clears its temporary cipher buffer. Clust arrays are ordinary owned memory and have no automatic secret-erasure guarantee. The [interoperability fixture](../cli/tests/fixtures/stdlib/crypto.cl) includes an external AES-GCM packet and digest and MAC reference bytes.

## SQL

[core.sql](../stdlib/sql.cl) provides a synchronous SQLite driver. `open(path)` opens or creates a file, and `memory()` creates a private in-memory database. `database.execute(sql)` runs a single statement that returns no columns. Use `prepare(sql)` and bind values separately. Multiple statements in one input are rejected. The adapter copies text and blobs across the [SQLite statement boundary](https://www.sqlite.org/c3ref/prepare.html).

1. Inspect `parameters()` and bind positions starting at 1 with `bind_i64`, `bind_f64`, `bind_text`, `bind_blob` or `bind_null`.
2. Call `execute()` for writes. Query `changes()` and `last_insert_id()` on the database for the previous write.
3. For queries call `step()` until it returns false. Columns start at 0. Check `columns()`, `column_name(i)` and `kind(i)`. The typed readers are `integer(i)`, `real(i)`, `text(i)` and `blob(i)`. Check `NULL` separately. Returned text and blob data remain valid after stepping.
4. `reset()` clears bindings and resets the cursor. `close()` releases the underlying statement for all aliases. Statements retain their database. Closing a connection with outstanding statements reports `BUSY`.

`database.transaction(action)` uses BEGIN IMMEDIATE and calls a synchronous function taking the database and returning `Result<(), i32>`. Success commits. A failed callback or commit triggers rollback through scope cleanup. Keep transaction control in the wrapper. SQLite errors map to `-1000 - code`, with the last database diagnostic available via `error()`. See the [SQL fixture](../cli/tests/fixtures/stdlib/sql.cl).

## Profiling and diagnostics

[core.profile](../stdlib/profile.cl) provides explicit timing intervals and process diagnostics. `snapshot()` reads the PID, cumulative user and system CPU time in microseconds, peak resident memory in bytes, context switches and major page faults. Counters are process-wide and sampled separately. `start()` starts a profile. Each `lap(name)` records monotonic elapsed nanoseconds and the change in CPU time since the preceding lap. `report()` returns a JSON object with the last snapshot and ordered laps. The [profile test](../cli/tests/fixtures/stdlib/profile.cl) also exercises a suspended task. This interface measures instrumented intervals and does not sample call stacks.
