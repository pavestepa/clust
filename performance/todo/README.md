# Todo backend experiment

The [Clust service](clust/main.cl) uses the bundled [HTTP](../../stdlib/http.cl) and [JSON](../../stdlib/json.cl) helpers. The same source builds with ordinary COLI and with the experimental PURO planner. Compare the [byte buffer results](../results/2026-12-16/todo-bytes/README.md) with the [first local run](../results/2026-12-16/todo/README.md).

## Run from the repository root

```sh
python3 -B performance/todo/bench.py --samples 13 --replay-samples 41
python3 -B performance/todo/latency.py
```

The replay builds both Clust modes through `emit-llvm` and Clang, disabling Rust fallback. On macOS arm64 it also assembles [direct.s](direct.s). Binaries, generated IR before and after LLVM optimization, HTTP traces and JSON samples land under `target/todo`. No listener is required. The default experiment uses 2,048 creates in groups of 16. Use `--rounds 32 --samples 1` for a smoke test. Run with Python assertions enabled.

On macOS arm64, run `python3 -B performance/todo/sustained.py` after the build completes for 98,832 operations on a persistent set of 16 records. This workload compares Clust modes and assembly. It verifies the first response stream against the state model and checks every other stream against its digest.

For the requested Rust server, install Cargo dependencies through the usual Cargo registry and run the following. The second command compares a single persistent connection per implementation on loopback. The server processes are stopped after the test.

```sh
python3 -B performance/todo/bench.py --axum --rust-replay --samples 13
python3 -B performance/todo/latency.py --tcp --axum
```

- [Axum](axum/src/main.rs) uses a current-thread Tokio runtime, Hyper HTTP/1, Axum routing and Serde. It runs with TCP or Hyper over joined standard streams. Hyper controls its own output batching.
- [Rust replay](rust-replay/src/main.rs) shares [domain.rs](domain.rs) with Axum, including Serde validation and state changes. It consumes only the generated request grammar using Tokio buffered streams. Use `--rust-replay` to add it independently, or `--prebuilt-replay PATH` for an existing offline build. It cannot establish Axum or Hyper performance.
- [Handwritten assembly](direct.s) implements dispatch, decimal conversion, record storage, title copying, JSON output and buffering using AArch64 instructions and Darwin read/write calls. It expects trusted canonical frames with the exact request header order and JSON spelling emitted by the generator. It skips general input validation. It is an optimization reference for replay, with no listener and no claim of global optimality.
- [Transport](transport.c) supplies only buffered byte I/O and optional single-client loopback TCP for Clust. The application owns parsing, routing, storage, JSON validation and formatting. The [bounded C adapter](../../docs/ffi.md#borrowed-byte-buffers) uses the caller’s delimiter to read through a marker, and copies exact body lengths without retaining any pointer. This avoids crossing the ABI per byte. The LLVM path remains independent of the pending async socket migration. Use the same adapter object for both Clust builds.

## Try the service

After building, start one server at a time with `TODO_PORT=8080 target/todo/coli`, `TODO_PORT=8080 target/todo/puro` or `TODO_PORT=8080 target/todo/rust/release/todo-axum` (when built). The listener is restricted to loopback.

```sh
curl -i -H 'Content-Type: application/json' -d '{"title":"Write tests"}' http://127.0.0.1:8080/todos
curl -i http://127.0.0.1:8080/todos/1
curl -i -X PATCH -H 'Content-Type: application/json' -d '{"done":true}' http://127.0.0.1:8080/todos/1
curl -i -X PATCH -H 'Content-Type: application/json' -d '{"title":"Run tests"}' http://127.0.0.1:8080/todos/1
curl -i http://127.0.0.1:8080/todos
curl -i -X DELETE http://127.0.0.1:8080/todos/1
```

State lasts for the process lifetime. IDs start at 1 and are never reused. Each process permits 4,096 creations including deleted rows. Successful creation returns 201, reads and updates return 200, deletion returns 200 with JSON null, and missing IDs return 404. The Clust implementation stores a validated quoted title in a 128-byte row with a length and completion flag. The title must be nonempty and fit in 126 bytes including quotes. No authentication, persistence or concurrent request scheduling is implemented.

The Clust profile accepts HTTP/1.1 with Host, at most 8,192 header bytes, at most 1,024 body bytes, and Content-Length framing. It supports a single literal JSON key per update, validates escapes and UTF-8, and rejects duplicate lengths and transfer coding. Malformed framing ends the stream. The Rust service reserializes titles before measuring length, so noncanonical escape spellings near the size limit can differ. The timed corpus uses canonical payloads. Treat all implementations as research fixtures.

## Five-way PostgreSQL benchmark on Apple Silicon

Use native ARM64 Python on macOS, Cargo, Clang and PostgreSQL with `pg_config` on PATH. The following command runs Clust COLI, Clust PURO, Rust Axum, standalone Rust Hyper and handwritten Darwin AArch64 assembly against the same SQL adapter. The assembly implementation parses the canonical HTTP frames, selects the query, checks the JSON envelope and emits the reply. It does less validation and is intended only for the trusted corpus.

```sh
python3 -B performance/todo/compare.py --postgres --arm64 --samples 5 --results performance/results/postgres
```

By default the harness creates and stops a private PostgreSQL instance. The HTTP client uses one persistent loopback connection with one request in flight. Each sample has 10,496 requests including 82 warm-up requests. Five rounds put each variant in every position once. Each run has its own UTC timestamp directory under the selected output path. Read `summary.md` for medians, `samples.csv` for individual runs, `results.json` for build and input metadata and `*-ns.json` for request latencies in order after warm-up. The files are updated after every verified sample. Only a complete run should be used for ranking. Keep raw samples separate from the offline transcript checks.

## Paired Axum, Hyper and PostgreSQL runs

Run from the root with a release Rust toolchain, Clang, Python 3, Cargo registry access or cached dependencies, and PostgreSQL tools on PATH. Set `PG_CONFIG` to select a particular installation.

```sh
python3 -B performance/todo/compare.py --samples 8
python3 -B performance/todo/compare.py --postgres --samples 8
```

Each command builds COLI and PURO with the same Clust source and overflow policy, the Axum router and a standalone Hyper HTTP/1 service. Each sample starts a new process. The client rotates the order, validates all statuses and JSON values against the CRUD model, discards the first 82 requests for timing, and records p50, p99, throughput, peak process RSS and binary size under `target/todo/{memory,postgres}/tcp.json`. Throughput includes client-side validation. Latency ends before validation. Build durations are single invocations with the local Cargo cache and precompiled Clust adapters. They do not measure the clean/edit build gate.

The PostgreSQL run starts a private, disposable cluster accessible on a local Unix socket. Alternatively set `TODO_DATABASE_URL` to use an existing test database with permission to create temporary tables. Use an isolated test database. Both Rust servers and the [Clust router](clust/postgres.cl) use the same [libpq adapter](postgres.c), one session per process and one blocking query per valid request. PostgreSQL generates JSON from session-local rows. Each client validates input, invokes the adapter and emits the reply. The harness replaces only the in-memory router and its record formatter in the generated Clust source. The corpus uses at most 4,096 creations, canonical UTF-8 titles and a single outstanding request. This measures a sequential database path. Concurrent async database I/O, pool contention, durable writes, allocator parity and delayed retention remain separate experiments.

Use `--pipes` to replace TCP with standard streams, `--clust-only` to omit the Rust binaries, and `--rounds 32 --samples 1` for a short run. These modes write separately named results. To check the Clust database boundary without a running server, execute the following. On Darwin ARM64 the check also includes assembly. The second command links a transcript driver in place of libpq and checks operation selection, IDs, exact body bytes, invalid input and responses. It produces no database timings.

```sh
python3 -B performance/todo/compare.py --postgres --clust-only --build-only
python3 -B performance/todo/check_router.py
```
