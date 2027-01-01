# Network services in Clust

The bundled [network](../stdlib/net.cl), [TLS](../stdlib/tls.cl), [HTTP](../stdlib/http.cl), [URL](../stdlib/url.cl) and [JSON](../stdlib/json.cl) modules run with either complete runtime on Linux and macOS. Their fallible operations return `Result<T, i32>`. All counts refer to bytes.

## Run a REST service

Build the [counter example](../examples/rest_api/server.cl) and start it in one terminal.

```sh
cargo build --release --locked -p clust -p clust-runtime
target/release/clust build examples/rest_api/server.cl -o target/counter
target/counter --allow-shutdown
```

The program binds IPv4 loopback on a free port and prints its number. In a second terminal replace 49152 with that number.

```sh
base=http://127.0.0.1:49152
curl -i -X PUT -H 'Content-Type: application/json' -d '{"value":42}' "$base/counter"
curl -i "$base/counter"
curl -i -X DELETE "$base/counter"
curl -i -X POST "$base/shutdown"
```

Four concurrent handlers share one atomic integer. GET and HEAD read the counter, PUT accepts a signed 64-bit integer and DELETE resets the value to zero. A PUT has a 64 KiB body limit. The shutdown endpoint exists only with the explicit flag. It closes the listener and drains active handlers. Keep the example on loopback because it has no authentication.

## Addresses and sockets

| Operation | Contract |
| --- | --- |
| `ip(host, port)` | Validate a numeric IPv4 or IPv6 literal and return an owned `Address`. Use a bare IPv6 literal without brackets. Port zero requests an ephemeral bind. |
| `unix(path)` | Construct a filesystem Unix socket address. The pathname must fit the host's socket address including its NUL terminator. Use a private directory. |
| `resolve(host, port, ms)` | Return addresses in system resolver order. Numeric literals bypass DNS. |
| `listen_at(address)` | Bind and listen. `local_addr()` reports the actual endpoint. `accept(ms)` returns a connected `Stream`. |
| `dial(address, ms)`, `dial_host(host, port, ms)` | Connect directly or try each resolved address under a single deadline. Use `peer_addr()` and `local_addr()` to inspect the connection. |
| `bind_datagram(address)` | Bind UDP or a Unix datagram endpoint. `send_to(bytes, destination, ms)` sends one packet. `receive_from(buffer, ms)` returns its size and sender. An empty packet is valid. An oversized packet is consumed and returns `TRUNCATED`. |

A stream's `read(buffer)` and `write(bytes)` may make partial progress. Zero bytes from a positive-sized read means EOF. `write_range(bytes, start, count)` checks both bounds. `read_exact(count)` reports `UNEXPECTED_EOF` on a short stream. `write_all(bytes)` retries partial sends. `shutdown_write()` closes the sending direction, leaving the receiving direction available. Avoid concurrent operations on a single stream. Use separate accepted streams for concurrent clients.

Timeouts are monotonic milliseconds. Zero disables a socket deadline. Dialed streams inherit the original deadline including resolution time. Accepted streams start without a deadline. `set_timeout(ms)` establishes a fresh budget for all subsequent operations. A partial transfer before timeout or cancellation remains visible to the peer. Repeated `close()` calls are safe and close the endpoint for all aliases. Dropping the last handle releases the descriptor. A Unix bind never removes a pre-existing path. On close the adapter checks the device and inode of its own pathname before unlinking it.

The original fixed-size IPv4 `listen`, `connect` and `TcpSocket` API remains available for the [TCP echo example](../examples/tcp_echo/main.cl).

## TLS configuration

Install the OpenSSL 3 development headers and shared libraries before building the runtime. Both builders use `pkg-config --cflags-only-I openssl` when available. On macOS use Homebrew's `openssl@3` and configure `PKG_CONFIG_PATH` for that installation. On Linux the runtime loads `libssl.so.3`. The provider loads on the first TLS operation. Missing build headers or an unavailable provider return `TLS_UNAVAILABLE`. HTTPS never falls back to plaintext.

- `core.tls.connect(host, port, trust, ms)` resolves the host, connects, performs the handshake and returns a stream under one deadline.
- `core.tls.client(stream, host, trust)` upgrades a connected stream. An empty trust string selects the provider's default roots. A nonempty string names a PEM trust file. Clients check the chain and the DNS name or IP address. DNS names also set SNI.
- `core.tls.server(stream, chain, key)` accepts TLS on a connected stream. Supply a PEM certificate chain and matching unencrypted PEM key by file path. For HTTP set `server.enable_tls(chain, key)` before serving.
- The [provider adapter](../runtime/clust/network_tls.h) sets a TLS 1.2 minimum. It uses OpenSSL's [identity checks](https://docs.openssl.org/3.0/man3/SSL_set1_host/) and [nonblocking error handling](https://docs.openssl.org/3.0/man3/SSL_get_error/). A failed upgrade closes the stream. Cancellation or timeout during a pending TLS write makes the connection unusable. Call `shutdown_write()` for an explicit TLS close notification. Drop makes a best-effort attempt.

## HTTP/1.1

`core.url.parse(String)` accepts absolute HTTP or HTTPS URLs with a DNS name, IPv4 address or bracketed IPv6 address. Use `url.target` for the escaped path and query sent on the wire. Fragments stay local. `url.path()` decodes percent escapes, including escaped slashes. For segment-aware routing split the raw path before decoding each segment. `url.query()` and `parse_query` decode form parameters. A plus sign denotes a space in forms. `Query` preserves repeated keys, empty values and insertion order. `get` returns the first matching value. `add` appends and `encoded()` serializes. Generic `percent_encode` and `percent_decode` preserve the distinction between spaces and plus signs.

For a bounded response use `core.http.get(url, limit, ms)` or `request(method, url, headers, bytes, limit, ms, trust)`. Inspect `response.head.status`, `response.head.headers`, `response.body` and `response.json()`. HTTP status codes including 4xx and 5xx are successful exchanges. Transport, framing and size errors use `Result.Err`.

For streaming see the [client and handler](../cli/tests/fixtures/stdlib/http_stream.cl).

1. Call `open(url, ms, trust)`, then `begin_request(method, url, headers, length)`. Select a nonnegative byte count or `CHUNKED`.
2. Call `write_body(bytes)` for each block and `finish()` once. The writer enforces exact lengths or emits chunk framing.
3. Call `read_response()` and repeat `read_body(buffer)` with a nonempty buffer until zero. Alternatively use `collect(limit)` for the remaining body. A client can also read responses delimited by connection close.
4. A server handler receives the parsed `Head` and mutable `Connection`. Read the body the same way. Use `begin_response(status, headers, length)`, `write_body` and `finish` or the bounded helpers `reply` and `reply_json`.

Each connection carries one exchange with `Connection: close`. This interface targets origin-form requests and [HTTP/1.1 message framing](https://www.rfc-editor.org/rfc/rfc9112.html). It does not implement connection pooling, upgrades, HTTP/2 or automatic redirects. Heads and trailers are bounded to 32 KiB and 100 fields each. Chunk size lines are bounded to 8 KiB. Trailer fields are validated and discarded. Header lookup is ASCII case-insensitive. Writers own Host, connection and framing fields. Conflicting lengths, unsupported transfer codings, malformed line endings and forbidden trailer framing are errors. Discard a connection after an I/O or framing error.

`Server.new(listener, handler).serve(workers, ms)` runs a bounded set of linked handlers. Both arguments must be positive. The deadline covers each accepted connection including TLS and body traffic. A timed-out head gets a short grace period for a 408 response. Handlers control body limits and body error responses. Return `true` to keep serving, return `false` to initiate shutdown, or call `server.stop()` from a linked task. The single-use server closes the listener and waits for active handlers. Deadlines govern socket operations. User code doing separate work must arrange its own cancellation.

## JSON documents

`core.json.decode(bytes)` validates a whole UTF-8 document with up to 128 nested arrays or objects. It checks number syntax, escapes, surrogate pairs and trailing input. A `Value` owns its bytes. Inspect `kind()`, `as_text()`, `as_bool()`, `as_i64()`, `as_number()`, `keys()`, `get(key)` or `items()`. Decimal and exponent spellings survive exactly. The integer accessor requires an in-range integer token. Object lookup uses the last occurrence of a decoded key.

Create values with `object`, `array`, `integer`, `number`, `text`, `boolean` and `null_value`. Use `put(key, value)` or `push(value)` to append. Repeated keys remain in insertion order. `encode(value)` produces JSON bytes. The [format tests](../cli/tests/fixtures/stdlib/documents.cl) cover escaped strings, malformed input, numeric bounds, nested documents and query round trips.

## Platform boundary and errors

The private [POSIX adapter](../runtime/clust/network.c) exports versioned `clust_std_net_*` and `clust_std_dns_*` calls. Socket identifiers refer to retained handles on the owning scheduler. Byte arrays are borrowed for a call. Address results contain a family byte, two big-endian port bytes and the host bytes. The adapter returns a count or a negative status. Nonblocking calls retry after a cooperative one-millisecond timer. DNS uses at most 32 outstanding system resolver jobs. Each job owns a copy of the input and frees its result after both the task and resolver release it. A timeout ends the caller's wait even if the system lookup finishes later.

| Module | Error constants |
| --- | --- |
| `core.net` | `TIMED_OUT`, `LOOKUP_FAILED`, `ADDRESS_IN_USE`, `REFUSED`, `TRUNCATED`, `UNEXPECTED_EOF`, `TLS_ERROR`, `TLS_UNAVAILABLE` |
| `core.http` | `BAD_MESSAGE`, `TOO_LARGE`, `BAD_STATE` |
| `core.url` | `INVALID_URL` |
| `core.json` | `INVALID_JSON`, `WRONG_TYPE`, `NOT_FOUND` |

Shared errors include `core.io.INVALID`, `EXHAUSTED`, `IO_ERROR`, `BROKEN_PIPE`, `OVERFLOW` and `core.utf8.INVALID_UTF8`. The [integration tests](../cli/tests/commands/stdlib_network.rs) use only local endpoints. HTTPS tests need the OpenSSL CLI and OpenSSL 3 metadata in pkg-config. Certificates and keys are generated inside temporary test projects.
