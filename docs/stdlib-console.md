# Console applications

The [STD2 checkpoint](native-compiler-checkpoints.md#std2--console-applications) covers Linux and macOS. Both compiler drivers bundle the same Clust sources. Install a matching complete runtime beside the CLI or set `CLUST_RUNTIME_LIB` to its absolute path. The default Rust archive and the [Clust archive](../runtime/README.md#native-clust-runtime) include the same [POSIX adapter](../runtime/clust/system.c). Standalone leaf archives omit it.

```sh
cargo build --locked --release -p clust -p clust-runtime
target/release/clust run examples/grep/main.cl -- 'pub fn' stdlib/io.cl
target/release/clust build examples/wc/main.cl -o target/wc
printf 'one two\nthree' | target/wc
```

The counter prints `1 3 13`. The [examples](../examples/README.md#console-programs) need no application FFI. Synchronous operations block the calling thread, including waits for child processes. They do not suspend a Clust task or support task cancellation. Use the existing [asynchronous positional file API](../stdlib/README.md#migration-contract) for cancellable file requests.

## Streams and buffers

[core.io](../stdlib/io.cl) uses initialized `Array<u8>` values throughout. Use `buffer(size)` to allocate a zero-filled destination. Paths and text use `core.string.String`, constructed from a literal with `String.new("...")`.

| Function or type | Contract |
| --- | --- |
| `stdin()`, `stdout()`, `stderr()` | Borrow standard descriptors. Closing the wrapper leaves the process stream open. |
| `open_reader(path)`, `create_writer(path)`, `append_writer(path)` | Return an owned stream or an error. Read requires an existing file. Create truncates. Append creates or writes at the end. New file permissions start at 0666 subject to the process mask. |
| `Reader.read(data)` | Fill up to the initialized length. Use only the returned prefix. A positive request that returns zero reached EOF. An empty request can return zero without observing EOF. |
| `Writer.write(data)`, `write_range(data, start, count)` | Return the count accepted by one successful write. Ranges must fit the input. A short write is successful. |
| `write_prefix(data, count)`, `write_all(data)`, `write_text(text)` | Retry short writes until complete or an error occurs. A failure can leave a written prefix. Text output does not add a newline. |
| `copy(input, output)` | Transfer until EOF using a 16 KiB block. Return the byte count as `u64` or the first error. |
| `BufferedReader.new(reader, size)` | Own the stream and retain unread bytes. `read(out)` can return a short prefix. `read_line(line)` appends through LF, including LF, and returns the number appended. A final unterminated line is returned once. On error the appended prefix remains. |
| `BufferedWriter.new(writer, size)` | Own the stream. `write_all` and `write_text` buffer bytes. `flush()` retains the unsent suffix across an error. `pending()` reports its length. Retry the flush before continuing. |
| `close()` | Release the handle and report errors. A buffered writer first flushes. If flushing fails, the handle remains open for retry. A failed OS close consumes the handle. Drop closes owned handles and attempts any pending flush without reporting errors. |

A zero buffer size selects a one-byte buffer. A successful flush hands bytes to the OS without promising durable storage. The adapter retries interrupted reads, writes, opens and waits. It preserves the host signal policy, so a closed pipe can deliver SIGPIPE before an error is returned. The [short-write test](../cli/tests/fixtures/stdlib/short_write.cl) fills a nonblocking socket and resumes the same flush after the consumer starts.

## Files, paths and text

[core.fs](../stdlib/fs.cl) exposes `read_file`, `write_file`, `append_file`, `read_text` and `write_text`. Whole-file reads allocate space for the entire input. Use streams for unbounded input. Writes can truncate or partially update a file before an error.

`metadata(path)` follows symbolic links. `Metadata.size` is the host byte size. `is_file()` and `is_dir()` distinguish regular files and directories. Other kinds return false for both. `exists(path)` returns false for a missing component or a non-directory parent and propagates other failures. Avoid relying on an existence check to guarantee a subsequent open.

`create_dir` creates one level with mode 0777 subject to the process mask. `remove_dir` requires an empty directory. `remove_file` unlinks a single entry. `read_dir` returns UTF-8 entry names in host order, including hidden names but excluding `.` and `..`. If the buffer must grow, enumeration restarts and can observe concurrent changes.

[core.path](../stdlib/path.cl) works lexically on POSIX separators. `join` honors an absolute child. `file_name` and `parent` skip trailing separators. The parent of a single relative component is `.`. `extension` returns the suffix after the last non-leading dot or empty text. `normalize` collapses repeated separators and dot components, preserves leading relative `..` components and stops at the absolute root. It does not resolve symlinks. `is_absolute` checks for an initial slash.

[core.utf8](../stdlib/utf8.cl) converts between `String` and bytes with `encode`, `decode` and `decode_range(bytes, start, end)`. Decoding checks the entire half-open interval. Truncation, invalid continuation bytes, overlong sequences, surrogates and out-of-range scalars fail. Binary streams preserve arbitrary bytes. Embedded NUL is valid in text data and rejected in paths, variable names and child arguments.

## Environment and child processes

[core.env](../stdlib/env.cl) provides `args()`, `get(name)` and `current_dir()`. The executable name occupies index zero. Empty arguments and whitespace survive unchanged. Pass arguments after `--` with `clust run`. An empty variable returns an empty string. A missing variable returns `MISSING`. Empty names and names containing `=` are invalid. An invalid UTF-8 value or argument fails the corresponding call.

[core.process.run(program, arguments)](../stdlib/process.cl) takes a nonempty program name and an `Array<String>` excluding the program name. It uses POSIX PATH lookup, supplies separate arguments without shell parsing, inherits the environment, working directory and standard streams, and waits for that child. File streams opened by `core.io` have close-on-exec set. A normal exit returns `Ok(status)`, even for nonzero status. Signal termination returns `Ok(128 + signal)`. A reported launch or wait failure returns `Err(code)`.

## Time, diagnostics and testing

[core.time](../stdlib/time.cl) represents a `Duration` in unsigned 64-bit nanoseconds. `Duration.new` accepts nanoseconds. `from_millis`, `from_secs` and `checked_add` reject overflow independently of arithmetic mode. `as_nanos` is exact. `as_millis` and `as_secs` truncate. Asynchronous `sleep_for` uses `ceil_millis` and the existing cancellable timer scheduler.

`instant()` uses the monotonic clock. Use `elapsed()` or `duration_since(earlier)` for intervals. `system_time()` reads the real-time clock and `since_epoch()` measures from the Unix epoch. Real time can move backwards. `duration_since` and `checked_sub` return `BACKWARDS` for negative intervals. The adapter accepts clock samples from zero through signed 64-bit nanoseconds and returns `OUT_OF_RANGE` otherwise.

[core.log](../stdlib/log.cl) provides `Logger.new(minimum)`, `enabled(level)`, `log(level, message)` and the convenience function `error(message)`. Levels are Debug, Info, Warn, Error and Off. Each visible record writes a level, a space, the message and LF to stderr. Logging returns a write result.

[core.testing](../stdlib/testing.cl) provides fail-fast `assert_bytes` and `assert_text`. Use `Suite.new()`, `check(name, condition)` and `run(name, callback)` for independent boolean tests. A false result logs a failure and allows subsequent tests to run. Return `exit_code()` from main for a zero or one process status. `total()` and `failed()` expose counts. Language faults retain their usual termination behavior.

## Error codes

The synchronous APIs use `Result<T, i32>`. Match codes programmatically and use `core.io.message(code)` for a short diagnostic. Platform errno values stay private. Allocation faults follow ordinary Clust rules.

| Codes | Meaning |
| --- | --- |
| −1, −2, −3, −4 | `INVALID`, `MISSING`, `DENIED`, `EXISTS` |
| −5, −6, −7, −8 | `NOT_DIRECTORY`, `EXHAUSTED`, `OVERFLOW`, `IO_ERROR` |
| −9, −10, −11, −12 | `core.utf8.INVALID_UTF8`, `BROKEN_PIPE`, `IS_DIRECTORY`, `WOULD_BLOCK` |
| −13, −14 | `NOT_EMPTY`, `core.time.BACKWARDS` |

`core.time.OUT_OF_RANGE` uses −7. The existing asynchronous file and network APIs retain their own error contracts.
