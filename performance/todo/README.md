# Todo backend experiment

The [Clust service](clust/main.cl) uses the bundled [HTTP](../../stdlib/http.cl) and [JSON](../../stdlib/json.cl) helpers. PURO runs by default after COLI verification. The comparison builds the same source with planning enabled and disabled. Compare the [byte buffer results](../results/2026-12-16/todo-bytes/README.md) with the [first local run](../results/2026-12-16/todo/README.md).

## LIRA, SEAL and ARCO on Todo

The [December 27 comparison](../results/2026-12-27/todo/README.md) keeps the default R345c runtime fixed between checked PURO and A3. It includes COLI-only, Rust Hyper with Serde, the Hyper-hosted assembly codec and the standalone handwritten ARM64 server. The separate R12 test changes the service implementation. The sequential test puts parsing, routing and storage in the Clust application and replays requests through standard streams.

Use a Darwin ARM64 host, the cached Cargo dependencies, Clang, Python 3.9 or later and `pg_config` on PATH. The adapter links libpq, but the measured servers store rows in memory. Run these commands from the repository root with other benchmarks idle.

```sh
set -e
cargo build --offline --locked --release -p clust -p clust-runtime
study=performance/todo
python3 -B "$study/semantic_bench.py" build
python3 -B "$study/semantic_bench.py" measure
python3 -B "$study/semantic_replay.py"
python3 -B "$study/semantic_streams.py"
PYTHONPATH="$study" python3 -B performance/results/2026-12-27/todo/recheck.py
```

[The concurrent runner](semantic_bench.py) reuses the [private socket-pair harness](socket_bench.py). It saves frozen executables, hashes, measured samples and CSV summaries under `target/todo-architecture`. The archived run used the same `target/semantic/baseline` PURO executable as the [five-kernel study](../results/2026-12-27/architecture/README.md). If present, this executable must match the archived hash. If absent, the runner uses the default mode of the current CLI and records `frozen=false`. That replay cannot establish the historical compiler's time or RSS. The runner verifies that the current default reproduces the PURO handler IR. To regenerate the HTTP CSV without binaries, copy the [raw file](../results/2026-12-27/todo/http.json) into a temporary directory and run `python3 -B performance/todo/semantic_bench.py report --input PATH` on that copy.

[The sequential replay](semantic_replay.py) includes the complete Clust application with the C transport, the separate Rust Hyper executable and the handwritten batch implementation. [The R12 study](semantic_streams.py) builds both compiler configurations with the same stream flags. When the executables match, it times one copy against the default server and the two external controls. No production flags are changed.

## Async runtime and standalone ARM64

See the [stage report](../results/2026-12-25/async-runtime/README.md) and
[runtime contracts](../../docs/runtime-optimizations.md#puro-service-plans).
Run on Darwin arm64 from the repository root with Clang, Python 3.9+, the locked Cargo
dependencies cached, and libpq development files available through `pg_config`.
No database or TCP listener is needed for the measurements.

```sh
set -e
cargo build --locked --offline --release -p clust -p clust-runtime
python3 -B performance/todo/test_async_runtime.py
probe=performance/todo/async_runtime.py
python3 -B "$probe" controls
for stage in r0 r1 r2 r2b; do
    python3 -B "$probe" "$stage" --build
    "target/async-puro/$stage" --quiet
    rounds=12
    if [ "$stage" = r2 ]; then rounds=15; fi
    python3 -B "$probe" "$stage" --rounds "$rounds"
done
python3 -B "$probe" r2 --long --rounds 10
python3 -B "$probe" r2b --long --rounds 12
python3 -B "$probe" report
```

The [runner](async_runtime.py) keeps frozen executables and writes JSON under
`target/async-puro`. Use the same `--output-dir` on all commands to keep another series.
Each native build uses the same PURO handler. The build-time `TODO_RUNTIME_STAGE` control
selects the runtime policy. Native PURO defaults to [R345c](#combined-r3-and-r4-with-adaptive-r5).
Set `TODO_RUNTIME_STAGE=r2` at build time for the previous baseline. The COLI adapter retains the
original paths. Comparing COLI with PURO now includes these host policies unless R0 is forced.

The [standalone server](async_pg/server.s) is handwritten Darwin ARM64, including its
event loop, connection slots, HTTP/1.1 framing, JSON handling, table and response writer.
The old `arm64` mode still means a codec under Hyper. The new `arm64-server` process uses
only libSystem for OS access and startup. It accepts the same inherited Unix streams as
the other servers. For a separate local smoke test set `TODO_ARM64_TCP=1` and run
`target/async-puro/arm64` without `TODO_PAIR_FDS`. It requests an ephemeral loopback port
and prints it on standard output. Stop the process after the smoke test.

Use only the trusted [client corpus](async_pg/src/load.rs). The assembly server supports
2,048 connections, IDs 1 through 65,535, a fixed header sequence, canonical title escaping
and up to 256 decoded title bytes. It retains escaped bytes and does not validate general UTF-8.
It is a specialized performance control. Invalid input may close the stream or fail the run.

### PURO scheduling experiments R3 through R6

The [results](../results/2026-12-25/async-next/README.md) include all measured rounds.
R3, R4, R5 and R5wake each start at R2. Keep the uninstrumented server measurements
separate from the allocation and scheduler probes. Run each command sequentially.

```sh
set -e
cargo build --locked --offline --release -p clust -p clust-runtime
cargo test --locked --offline --release -p clust --test compiler_modes
out=target/async-next
mkdir -p "$out"
run_stage() {
    python3 -B performance/todo/async_runtime.py --output-dir "$out" "$@"
}
run_stage controls
run_stage r2 --build
for stage in r3 r4 r5 r5wake; do
    run_stage "$stage" --build
    "$out/$stage" --quiet
    "$out/$stage" --ignored --exact tests::native_1024_socket_pairs
    run_stage "$stage"
    run_stage "$stage" --long
done
cargo test --locked --offline --release -p clust-runtime --test send_storage -- --nocapture
CLUST_WORKERS=2 cargo run --locked --offline --release -p clust-runtime --example scheduler_probe > "$out/scheduler.csv"
run_stage report
```

The scheduler probe uses two workers and a pending read. It checks the wakeup delay
of each of 96 worker jobs, 48 timer deadlines and the final byte. The busy case adds
7,500 owner-local ready phases. Only the mixed probe submits worker jobs.
The HTTP run of R5wake checks the idle path.

The [R6 runner](async_owners.py) builds R2 and standalone R4 explicitly. Its results
cover those two stages even when the default changes. Each process
owns a disjoint stream set. The launcher creates the pairs before timing and uses
one client process. The TCP variant creates loopback streams and enables TCP_NODELAY
on both ends. Handshakes and acceptance are outside the measured interval.

```sh
run_owners() {
    python3 -B performance/todo/async_owners.py --output-dir "$out" --backend kqueue "$@"
}
run_owners --build --owners 1
run_owners --owners 4
for n in 1 4; do
    run_owners --owners "$n" --long
    run_owners --owners "$n" --transport tcp
    run_owners --owners "$n" --transport tcp --long
    run_owners --owners "$n" --transport tcp --postgres --pool 16
done
run_stage report --csv "$out/summary.csv"
```

The optional database requires permission to initialize a local cluster. Leave
`TODO_DATABASE_URL` unset. The private database uses one shared table and a fixed
total number of sessions. The runner verifies that no rows remain after each sample.
The standalone assembly server has no PostgreSQL adapter. Database runs exclude it.

On a Linux host build the native compiler and runtime there, then repeat the owner
commands with `--backend epoll` and separately `--backend uring` where allowed.
Supply `--build` on the first run on each host. Explicit selection prevents fallback.
The Linux harness skips Darwin assembly. Use separate output directories for each host.


### Verify the native PURO default

Run from the repository root with the [build prerequisites](#async-runtime-and-standalone-arm64).
The compiler test checks that only eligible scalar exports receive the resume marker.
The server tests exercise the default, R2 and explicit R345c with the same compiler.
Cargo reads `TODO_RUNTIME_STAGE` at build time. Changing it after launch has no effect.

```sh
set -e
cargo test --locked --offline --release -p clust --test compiler_modes only_verified_scalar_leaves_can_resume_locally -- --exact
(
    unset TODO_RUNTIME_STAGE
    export TODO_CLUST="$PWD/target/release/clust"
    check_todo_runtime() {
        cargo test --release --locked --offline --manifest-path performance/todo/async_pg/Cargo.toml \
            --target-dir target/async-combined/pairs --no-default-features --features native
    }
    check_todo_runtime
    TODO_RUNTIME_STAGE=r2 check_todo_runtime
    TODO_RUNTIME_STAGE=r345c check_todo_runtime
)
```

`default_and_reference_runtime_policies` checks the schedule and transfer options.
`verify_resume_contract` runs in the default and R345c builds. It checks that the
generated handler permits one receive, rejects pipelined input and closing responses,
and leaves COLI on its ordinary path. The full comparison below also exercises 1,024
socket pairs and the endpoints that require inherited descriptors.

### Combined R3 and R4 with adaptive R5

[Measurements and decisions](../results/2026-12-25/async-combined/README.md)
cover the following build-time choices. The selection applies to the native PURO adapter.
An unset `TODO_RUNTIME_STAGE` selects the same policy as `TODO_RUNTIME_STAGE=r345c`.
Keep the CPU and allocation probes separate from HTTP timing.

| Stage | Transfer and ready-queue policy |
| --- | --- |
| `r34` | Store the completion inside the transfer frame. Resume a proven local leaf once on the final nonempty write. |
| `r5adaptive` | Keep R2 transfers. Use the adaptive ready budget and notify a parking owner. |
| `r345` | Combine R34 with the adaptive budget. All eligible leaves can resume locally. |
| `r345b` | Allow local completion only on large ready turns. |
| `r345c` | Account for outstanding I/O when choosing both the budget and the local completion hint. |

Run these commands from the repository root on Darwin ARM64 after building the release
compiler and runtime. All comparison builds share the same Clust proof and client code.
The experiments retain the R2 baseline and rotate Hyper and the standalone assembly
server in every round. Use separate output directories for different source revisions.

```sh
set -e
out=target/async-combined
combined() {
    python3 -B performance/todo/async_runtime.py --output-dir "$out" "$@"
}
combined controls
for stage in r2 r34 r5adaptive r345 r345b r345c; do
    combined "$stage" --build
    "$out/$stage" --quiet
    "$out/$stage" --ignored --exact tests::native_1024_socket_pairs
done
combined r34
combined r345
combined r345 --long
for stage in r345b r345c; do
    combined "$stage"
    combined "$stage" --ramp
    combined "$stage" --long
done
combined report --csv "$out/summary.csv"
CLUST_WORKERS=2 cargo run --release --locked --offline -p clust-runtime --example scheduler_probe > "$out/scheduler-final.csv"
```

The ramp keeps 1,024 preconnected Unix streams on one owner, warms them once, then
runs 16, 64, 1,024, 64 and 16 active clients in order. The client always completes a
whole CRUD cycle before changing the active set. Each level has its own timer. Overall
throughput divides all requests by the sum of the five intervals. The aggregate p99
pools individual latencies. In the CSV, the ramp aggregate lists the open stream count,
phase rows list active streams and only the aggregate has CPU and RSS readings.

To check the [saved series](../results/2026-12-25/async-combined/README.md) without
rerunning the load generator, regenerate the CSV from the nine raw JSON files.
The report validates round coverage, request counts, rates and percentile ordering.
It prints the median of paired changes within rounds. The CSV lists each server's
median separately, so dividing two CSV rates can give a different percentage.

```sh
set -e
mkdir -p target
results=performance/results/2026-12-25/async-combined
python3 -B performance/todo/async_runtime.py report --output-dir "$results" --csv target/async-combined-recheck.csv
cmp "$results/summary.csv" target/async-combined-recheck.csv
```

## R345c and stream optimizations with PostgreSQL

Use the [PostgreSQL check](../specializations/README.md#postgresql-check) for
R345c, R7 and the R11 send cache against Hyper and the Hyper-hosted ARM64 codec.

```sh
python3 -B performance/specializations/postgres.py --quick
```

## Live TCP and PostgreSQL in one command

See the [verified live measurements](../results/2026-12-16/puro-backend/live/README.md) for all six variants, per-operation latency and the comparison with the in-memory runs.

Run [live.py](live.py) in a local terminal on Apple Silicon with Cargo, Clang, Python 3.9+ and a PostgreSQL server installation. No running database is required.

```sh
python3 -B performance/todo/live.py
```

The launcher selects a complete PostgreSQL installation from `PG_CONFIG`, the current PATH or Homebrew. It clears inherited database connection settings for its child processes. Each run creates a private temporary PostgreSQL cluster on a Unix socket, starts HTTP servers on loopback TCP, validates the CRUD responses and empty table after each sample, then stops the cluster. It does not connect to your existing database. Leave other benchmarks stopped while it runs.

The default matrix includes native COLI, native PURO, native PURO with bounded test buffers, Rust Hyper and Rust Axum. When the exact previous compiler used for the socket comparison is available under `target/parity/before`, the launcher also builds a previous PURO server. It rotates all variants across 1, 16, 64, 256 and 1,024 connections with 16 database sessions. Each sample has one warm-up cycle per connection and 4,096 timed cycles of seven requests each. The server builds use release optimization and checked overflow. The bounded buffer control is experimental.

- `--check` builds and runs offline tests without starting a listener or database.
- `--quick` runs one short functional round at 1 and 16 connections.
- `--resume` verifies the latest interrupted run and continues missing samples on a fresh cluster. Keep the compiler, binaries and tools unchanged.

Each launch writes a log under `target/todo-live`. The timestamped directories in `target/todo-live/runs` contain `results.json`, `samples.csv`, `summary.md` and per-connection latency files. The launcher recomputes all sample statistics from the raw files before updating `target/todo-live/latest.txt`. A partial run stays available for inspection. Use the same command with `--resume` after an interrupted run.

## Checked Todo comparison without a listener

The [December 25 comparison](../results/2026-12-25/puro-round2/README.md#todo-in-memory)
separates CRUD from seeded GETs. The [workload-length experiment](../results/2026-12-25/puro-round2/README.md#todo-workload-length)
keeps 1,024 socket pairs open for 7, 28 or 112 requests per connection. Report the request
count alongside throughput and p99. Use the three hosted variants to compare codecs on Hyper.
Comparing a native server with a hosted one also changes the HTTP adapter and request scheduling.

See the [concurrent and sequential results](../results/2026-12-16/puro-backend/README.md). Run each command separately from the repository root on Apple Silicon. Use native Python 3.9 or later with assertions enabled, the release Rust toolchain, locked Cargo dependencies, Clang and `pg_config` for the async crate. A PostgreSQL server is unnecessary. The previous compiler is optional. Add `--previous /absolute/path/to/clust` to each command for a same-source comparison with an earlier release binary.

```sh
python3 -B performance/todo/socket_bench.py
python3 -B performance/todo/socket_bench.py --probe
python3 -B performance/todo/socket_bench.py --scratch --cycles 16384 --samples 12 --connections 1 64 1024
python3 -B performance/todo/backend_bench.py
```

- [Socket comparison](socket_bench.py) starts distinct server and load-generator processes with preconnected Unix socket pairs. It exercises the existing async handlers against process-local test storage. Use `--connections 1 16 --cycles 64 --samples 1` for a smoke run. The default 1,024-stream run needs at least 2,080 open descriptors. Each test endpoint consumes inherited sockets exclusively. The launcher owns the descriptor list and runs the ignored endpoint tests. Running them alone cannot supply the streams.
- `--probe` links [allocation counters](allocations.c) only into separate native test builds. It counts Clust vector storage requests over 65 seven-request cycles, including warm-up. These counters exclude allocations in the runtime and Rust host.
- `--scratch` adds a [single-threaded buffer reuse control](scratch.c) for a separate experiment. It redirects the native Clust vector allocator to four 4 KiB slots. Invalid frees, capacity violations, excess simultaneous allocations or outstanding buffers at shutdown fail the run. Only use this with the bounded test workload. The raw per-step arrays store p50 and p99 in microseconds, in that order.
- [Sequential comparison](backend_bench.py) measures checked application builds and HTTP replay. Its [synchronous Rust control](sync.rs) uses the Clust C transport, httparse and the existing Rust store with Serde. It obtains Rust dependency paths from the locked Axum build. The edit lowers the maximum number of creations by one. Both limits are exercised before timing. Use `--builds 1 --samples 1` for a short run.

The scripts write `sockets.json`, `allocations.json`, `scratch.json` and `backend.json` under `target/todo-backend`. The two servers use distinct routing and storage implementations. The shared Hyper codec controls isolate the codec boundary. Compare native PURO to native COLI to isolate planning. Keep these results separate from the live database runs below.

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

## Concurrent PostgreSQL benchmark

Run on Apple Silicon with native ARM64 Python 3.9+, Cargo, Clang and PostgreSQL development and server tools. Set `PG_CONFIG` to select an installation. Leave `TODO_DATABASE_URL` unset. The runner creates a private UTF-8 cluster on a Unix socket and disposes of it after the run. The server uses a regular table shared by all sessions. PostgreSQL keeps its default durability settings.

```sh
python3 -B performance/todo/async_bench.py
```

For a quick live check use `--samples 1 --connections 1 16 --cycles 64`. Use `--build-only` for a release build, codec tests and 1,024 concurrent in-memory HTTP streams per variant without a database. The test store is excluded from the benchmark executable.

If macOS temporarily runs out of local TCP addresses, the runner discards that attempt and retries the same sample after 5, 15, 30 and 60 seconds. Each retry starts a fresh server, truncates the table and repeats warm-up before timing. Other errors stop the run.

Resume an interrupted run with `python3 -B performance/todo/async_bench.py --resume RUN_DIR`, where `RUN_DIR` is the timestamped directory containing `results.json`. The runner restores the original workload settings and verifies the binary hash, host platform, PostgreSQL version, sample order and raw timings. It starts a fresh private cluster, records the restart boundary and continues at the first missing sample. Do not start a second runner against an active directory.

| Parameter | Default |
| --- | --- |
| Persistent HTTP/1.1 connections | 1, 16, 64, 256, 1,024 |
| PostgreSQL sessions per server | 16 preconnected sessions, set with `--pool` |
| Measured work per sample | 4,096 cycles split evenly across clients, 28,672 requests |
| Warm-up | One complete cycle per connection before the common start |
| Repetitions | Five rounds, rotating all five variants through each position |

Each sample starts a new server and a separate load generator on loopback. The default five variants and the load generator each use one Tokio thread. Each connection owns a distinct positive ID and issues one request at a time. A cycle creates a task at `/todos/{id}`, reads it, updates the done flag, changes the title, reads it, deletes it and checks for a 404. The driver validates every status, JSON content type and response byte against a precomputed model. Titles include UTF-8, quotes, backslashes and newlines. The table must be empty after each sample.

The five default variants use the [same pool](async_pg/src/db.rs), FIFO admission, nonblocking libpq, parameterized SQL and one autocommitted query per request. PostgreSQL returns ordinary columns. The [server](async_pg/src/main.rs) uses Hyper for HTTP/1 and adds Axum routing and extractors in the Axum variant. Both Rust variants use Serde JSON. [Clust](async_pg/codec.cl) and [Darwin ARM64](async_pg/codec.s) decode request bodies and serialize responses in their own code through synchronous, call-scoped buffers. Their parsers cover the trusted workload grammar. Both Clust builds use the same source with PURO disabled or enabled. The build checks that only the optimized IR contains fast byte paths.

The default run measures end-to-end HTTP and database performance with a shared Rust async host. It cannot isolate native Clust scheduling or compare independent HTTP stacks. The synchronous experiment below uses a different workload and generates JSON in SQL. Compare variants within one experiment at a fixed connection count.

Each run gets a UTC directory under `performance/results/postgres-async` or `--results`. The runner updates `summary.md`, `samples.csv` and `results.json` after each verified sample. Each `*-ns.json` stores request latencies by connection ID in cycle order. Latency runs from the request write through the final response byte and includes pool wait. Throughput includes client validation. Percentiles use nearest ranks within each sample. The summary reports medians across samples. Peak RSS and CPU time cover the server's lifetime including warm-up. Only use runs marked `complete` for comparisons.

### Native Clust networking

Run the five controls and two native Clust variants together from the repository root.

```sh
python3 -B performance/todo/async_bench.py --native
```

The native run uses seven rounds by default, so each variant runs in each position once per concurrency level. The default matrix has 245 samples and 7,024,640 timed requests. For a live smoke test add `--samples 1 --connections 1 16 --cycles 64`. For a build and local tests without TCP or PostgreSQL add `--build-only`. The usual `--resume RUN_DIR` restores native mode and checks both executable hashes.

| Variant | Scheduling and transport | HTTP and JSON |
| --- | --- | --- |
| `coli`, `puro` | Tokio and Hyper | Hyper HTTP with Clust JSON |
| `native-coli`, `native-puro` | Clust continuations and kqueue | Clust request parsing, response headers and JSON |

The [native process](async_pg/src/native.rs) builds separately with only `clust-runtime` as a direct Cargo dependency. The runtime and the benchmark adapter are written in Rust. The adapter finds the end of each HTTP header and passes the bounded input to the [Clust handlers](async_pg/http.cl). They use the [same JSON implementation](async_pg/codec.cl) as the hosted Clust variants. PURO lowers eligible byte operations, including searches for delimiters, to guarded bulk operations. Both native variants reuse the TCP buffers, retain partial requests and preserve the order of pipelined messages. Each connection has at most one database operation in flight.

Both hosts share the [SQL and nonblocking libpq state machine](async_pg/src/pg.rs), session count, FIFO admission policy and load generator. The native pool uses owner-local queues and waits on the PostgreSQL socket through the Clust driver. The load generator still uses Tokio in a separate process. Compare native COLI with native PURO for the effect of compiler planning. Comparing hosted and native Clust also changes HTTP parsing, buffering and pool scheduling. The fixed HTTP/1.1 subset is designed for the local benchmark corpus.

For an additional kqueue test with 1,024 Unix socket pairs and a test store, allow at least 2,176 open descriptors in the shell and run this after building Clust.

```sh
cargo test --release --locked --manifest-path performance/todo/async_pg/Cargo.toml --no-default-features --features native -- --include-ignored
```

### Paired native runtime builds

To compare the same application before and after a runtime change, preserve the old `todo-native` executable outside the Cargo build directory before rebuilding. Pass that copy explicitly. The current workspace has a local copy at `target/todo/pre-kqueue` from the last native run. Cargo build artifacts are excluded from Git.

```sh
python3 -B performance/todo/async_bench.py --native-baseline target/todo/pre-kqueue
```

This runs the previous and current native servers with both COLI and PURO, rotating all four variants through each position twice over eight rounds. The defaults produce 160 samples and 4,587,520 timed requests. The two servers use the same generator, PostgreSQL cluster, SQL and pool size. The runner records both hashes and rejects identical builds. Pass the same baseline path again with `--resume RUN_DIR` to continue a partial run. Use the same compiler and application source for both builds to isolate runtime changes.

### Native latency profile

Run from the repository root on Apple Silicon with PostgreSQL tools on PATH.

```sh
python3 -B performance/todo/async_bench.py --profile-native
```

This builds the instrumented server in a separate target directory and rotates native COLI and PURO over eight rounds. Defaults cover 1, 16, 64, 256 and 1,024 clients with 16 PostgreSQL sessions. The 80 samples contain 2,293,760 measured requests. To focus on queueing, repeat with `--connections 1024 --pool 32` and compare against 16 sessions at the same concurrency. The normal benchmark omits the instrumentation.

The server preallocates one record per request and exports the records after the last client disconnects. The runner joins records to client timings by workload ID and request ordinal, checks completeness and removes each client's warm-up prefix. The timestamped directory under `performance/results/postgres-async-profile` contains the following files.

- `summary.md` shows medians of per-round stage percentiles, then mean stage durations for the slowest 1% of **the same client requests** in each round. Each round has equal weight. Independent stage percentiles cannot be added to reproduce client p99.
- `samples.csv` and `results.json` preserve the per-round metrics, including the number of queued requests and latencies above 15 ms.
- Each `*-ns.json` stores the measured `ns_by_connection` and matching `stages_ns_by_connection` arrays. Read `stage_names` for the order of the ten durations in each record. The same indices identify the client and request in both arrays. Resume interrupted runs with `--resume RUN_DIR`.

| Component | Measurement boundary |
| --- | --- |
| Pool | Submission to assignment of a session when queued. Immediate acquisition records zero. |
| PG wait | Sum of read and write waits requested by libpq through completion observed by the readiness driver. Includes admission, database execution during the wait, transport and any delay before the worker observes readiness. |
| PG queue | From each observed readiness completion to entry into the libpq continuation. |
| Other queues | Dispatch of receive completions, assigned session handoffs and forked replies. |
| PG active | Remaining elapsed time handling the database operation, including send, consume and row decoding. |
| HTTP | Framing, additional fragments, query parsing and response construction. |
| Send | Response submission through the last successful send, including partial writes. |
| Outside | Client duration minus the server interval from first receive completion through last send completion. Includes client work and transport outside those boundaries. A delayed timestamp after a syscall can make this residual negative. |

The timestamps are observed in userspace. A high PG wait alone cannot isolate PostgreSQL execution time or kernel notification delay. Profiling adds clock reads and trace storage. Server CPU includes report serialization and RSS includes the trace. Use ordinary builds for throughput and memory comparisons.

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

## Automatic service selection

The [F0 and F1 study](../results/2026-12-27/services/README.md) uses the same normal HTTP and codec sources as the earlier A3 comparison. F0 binds the checked exports to the existing framed owner. F1 additionally binds a private point store and its scoped reply. The binary control adds only the [copied checksum](../specializations/records.cl). Neither candidate sets a manual stream trial. The in-memory socket test is the only integration point for these plans. A production listener, a database connection, profiling or an explicit historical trial keeps its own path.

The binder reads fresh LLVM output from the [build adapter](async_pg/build.rs). Run the following from the repository root to test the adapter independently of the archived control binaries. Use a release compiler, a clean environment without `TODO_STREAM_TRIAL` or `TODO_RUNTIME_STAGE`, and the local toolchain described [above](#lira-seal-and-arco-on-todo).

```sh
cargo build --offline --locked --release -p clust
CARGO_TARGET_DIR="$PWD/target/service/lib" cargo test --offline --locked --manifest-path runtime/service/Cargo.toml
CLUST_SEMANTIC=f1 TODO_CLUST="$PWD/target/release/clust" TODO_PAIR_RECORDS=1 \
  cargo test --offline --locked --release --no-default-features --features native \
  --manifest-path performance/todo/async_pg/Cargo.toml --target-dir target/service/smoke
```

For matched timing retain the original `target/todo-architecture` tree from the A3 study, including the sequential and R12 controls. Rebuilding the older study in that directory can replace the pinned executables. The runner refuses mismatched hashes. Use the same Darwin ARM64 host and cached dependencies. Keep the [five-workload controls](../universality/README.md#automatic-service-selection) available. All runs are serial.

```sh
set -e
mkdir -p target/service
cp target/todo-architecture/a3-compiler target/service/frozen-a3
for stage in f0 f1; do
  python3 -B performance/universality/service.py "$stage"
  python3 -B performance/todo/service_bench.py "$stage"
done
python3 -B performance/todo/service_compare.py
python3 -B performance/todo/service_replay.py
python3 -B performance/todo/service_cost.py
python3 -B performance/todo/service_repeat.py
```

[Concurrent samples](service_bench.py), the [direct comparison](service_compare.py), [sequential replay](service_replay.py), [emission costs](service_cost.py) and the [short batch repeat](service_repeat.py) are written to `target/service`. The two stages in the archive used separately staged development drivers for the first two measurements. The final CLI was checked against their emitted modules. A fresh run using the final compiler records new compiler and host hashes. To recompute the archived summaries from raw samples alone, run the following command.

```sh
python3 -B performance/results/2026-12-27/services/verify.py
```

With the original working paths and generated inputs still present, add `--compiler target/release/clust` to check the 68 source files, diagnostics, both kernel modules and both service modules per stage. The verification writes `target/service/verification.json`. Embedded panic paths make byte-exact compiler comparisons sensitive to the checkout and staging locations.

### Direct byte transfers

The [F2 study](../results/2026-12-27/buffers/README.md) binds the same handlers to an optional [direct ABI](../../docs/semantic-planning.md#f2-direct-byte-transfers). To exercise the adapter and the [instrumented probe](buffer_probe.c) without any historical executables, use the Darwin ARM64 toolchain and a release compiler. Run from the repository root with the experimental environment variables unset.

```sh
cargo build --offline --locked --release -p clust
CLUST_SEMANTIC=f2 TODO_CLUST="$PWD/target/release/clust" TODO_PAIR_RECORDS=1 \
  cargo test --offline --locked --release --no-default-features --features native \
  --manifest-path performance/todo/async_pg/Cargo.toml --target-dir target/service/smoke-f2
python3 -B performance/todo/buffer_check.py
```

For matched measurements retain the A3, R12 and F1 controls described above, including the [CPU host](../universality/README.md#direct-byte-transfers), `target/service/f1-service` and `target/service/sequential`. Run serially. [Socket measurements](buffer_bench.py) include a separate comparison against F1 rebuilt with the same compiler, runtime and adapter. [Replay and compiler timings](buffer_replay.py) cover the standalone program and four compiler inputs. Measurements are saved under `target/service` and `target/semantic`.

```sh
python3 -B performance/universality/buffers.py
python3 -B performance/todo/buffer_bench.py
python3 -B performance/todo/buffer_replay.py
python3 -B performance/todo/buffer_records.py
python3 -B performance/results/2026-12-27/buffers/verify.py
```

The last command checks the archived samples without the original executables. With the original checkout paths and generated modules, add `--compiler target/release/clust` to recheck the 68 source programs, measured IR, callback counters and sanitizer probe. Byte-exact checks depend on the paths embedded in the emitted fault sites.

For the [isolated binary run](buffer_kernel.c), link the measured object without recompiling its IR. The driver reports raw nanoseconds and verified call counts for both entry points. Run after the socket measurement with other timing processes idle.

```sh
obj=$(find target/service/f2-service/pairs/release/build -name nativePuro.o -print)
clang -O3 -Wall -Wextra -Werror performance/todo/buffer_kernel.c "$obj" -o target/service/f2-kernel
target/service/f2-kernel > target/service/kernel.csv
```

### Pricing direct access

The [F3 study](../results/2026-12-27/selection/README.md) separates diagnosis, calibration and evaluation of the emitted prices. For verification without any historical executables, run the following command at the repository root with Python assertions enabled.

```sh
python3 -B performance/results/2026-12-27/selection/verify.py
```

New runs require Darwin ARM64 and the previous [F2 study](#direct-byte-transfers) including its compiler saved at `target/service/f3/frozen-f2` before rebuilding, the original Hyper client, service and sequential controls and the [pinned CPU driver](../universality/README.md#pricing-direct-access). The runners check hashes against the archived evidence. They write new samples to `target/service/f3` and `target/semantic`. Run serially with an idle host.

```sh
python3 -B performance/todo/selection_probe.py
python3 -B performance/todo/selection_pressure.py
cargo build --offline --locked --release -p clust --bin clust
python3 -B performance/universality/selection.py
python3 -B performance/todo/selection_bench.py
python3 -B performance/todo/selection_validate.py
python3 -B performance/todo/selection_blocked.py
python3 -B performance/todo/selection_replay.py
python3 -B performance/todo/selection_order.py
python3 -B performance/results/2026-12-27/selection/verify.py --compiler target/release/clust
```

The first two runs use the diagnostic `record-probe` feature and the F2 selector. The second uses a separate `record-client` for fixed sizes and batching. In the batched case the client checks all 56 response bytes and charges the group completion time to all seven requests. Only throughput is comparable across batching strategies. Counts of nonempty owner turns are external to the uninstrumented timing builds. Server CPU time covers process startup, warm-up, service and shutdown. Client CPU in the pressure experiment is the difference between combined child CPU and server CPU.

The main run uses uninstrumented adapters and the frozen client. The matched repeat builds F1, F2 and F3 from one checkout. Validation uses those same servers on new input sizes, equal-sized boundary cases, mixed and grouped frames, a changing active set and local TCP. Its additional 48-round repeat uses the original client. The [backpressure test](selection_blocked.py) fills eight additional server send queues before the owner reads the requests. Four clients close during the 256-stream run. The others verify their delayed response after the active clients finish. The standalone replay checks the complete application. Its [short repeat](selection_order.py) checks Mach-O instruction bytes and balances both executable positions in 128 paired runs. Compiler costs stop at LLVM emission. The final compiler check requires the measured checkout paths, original hashes and generated modules. It checks release parity, instruments a separate copy of the exact F3 service IR with sanitizers and verifies the F2 callback and allocation counts.

## Cumulative selectors after F3

Keep the checked F3 network and sequential controls, the F1 and F2 service executables and the original PURO, COLI-only, Hyper, ARM64 and manual R12 binaries. The [stage driver](advance_bench.py) checks their digests before each run. Its two new executables per checkpoint use the same Rust host, the same handler source and the same feature flags across stages. The server tests, offers and record thresholds are checked against F3. Run this immediately after the [CPU measurements](../universality/README.md#related-lengths-helper-effects-and-representation-costs) for the corresponding selector.

```sh
python3 -B performance/todo/advance_bench.py a4 --compiler target/release/clust
```

Repeat with `a5` and `a6`. Each checkpoint rotates ten HTTP implementations for twenty measured rounds and six binary implementations for twenty-four rounds. A3 and PURO share one verified HTTP timing slot. Each process runs alone during measurement. This is the concurrent in-memory service using the original local transport. There is no PostgreSQL connection.

Once the three series are complete, run the independent application replay and compiler cost comparison with the final release compiler.

```sh
python3 -B performance/todo/advance_replay.py
```

The replay uses all three selectors and the eight historical application controls. It validates each response and retains application routing, storage, transport and cleanup. The compiler comparison measures checked emission in fresh processes. Results are under `target/service/advance`. See the [archived measurements](../results/2026-12-27/advance/README.md).

## A7 release review

Keep the [previously measured controls](#cumulative-selectors-after-f3) including the A6 server and record binaries. Follow the [full sequence](../universality/README.md#a7-release-review) to include the CPU, compiler and independent application checks. The [service runner](review_bench.py) has three commands.

```sh
python3 -B performance/todo/review_bench.py network
python3 -B performance/todo/review_bench.py application
python3 -B performance/todo/review_bench.py cost
```

The first command rotates eleven HTTP implementations twice through each position and seven binary implementations four times. It uses private socket pairs with in-memory storage and checks the concurrent responses. A3 shares the PURO binary. The second runs the standalone application in 48 CRUD and 24 steady rounds. The third times checked LLVM emission in fresh processes for eight selectors. The subsequent [validation step](../universality/review_checks.py) compares the instruction sections of the A7, A6 and F3 standalone executables and balances their launch order over 120 additional CRUD rounds. See [measurements](../results/2026-12-28/review/README.md) for server peaks, application peaks and build peaks. The standalone build comparison also includes optimization and linking, with the original Rust dependencies and C transport already built. The suite does not measure PostgreSQL.

## A8.1 independent fragments

The [A8.1 procedure](../universality/README.md#a81-independent-fragments) reuses the A7 controls. Run the following stages in order for the Todo portion.

```sh
python3 -B performance/universality/fragments.py network
python3 -B performance/universality/fragments.py application
python3 -B performance/universality/fragments.py cost
python3 -B performance/universality/fragments.py builds
```

The HTTP rotation has 12 implementations and 24 rounds per case. The framed rotation has eight implementations and 32 rounds. Standalone replay uses 13 implementations and 52 CRUD or 26 steady rounds. The cost run measures checked LLVM emission. The last command builds the five isolated kernels and the standalone application, including an edited build of each. The [results](../results/2026-12-28/fragments/README.md) keep server RSS, standalone RSS and compiler RSS separate. No database or external transport is required.

## A8.2 internal entries

The [A8.2 rotation](../universality/README.md#a82-internal-entries) keeps A8.1 and the earlier frozen controls. The [results](../results/2026-12-28/entries/README.md) include 26 HTTP rounds for each of seven cases, 36 framed rounds, 56 standalone CRUD rounds, 28 steady rounds and 30 checked IR emissions per mode and module. Fresh and edited standalone builds include linking with the prebuilt dependencies. Network timings use private socket pairs and in-memory storage.

```sh
python3 -B performance/universality/entries.py network
python3 -B performance/universality/entries.py application
python3 -B performance/universality/entries.py cost
python3 -B performance/universality/entries.py builds
```

## A8.3 composition

The [A8.3 rotation](../universality/README.md#a83-composition) includes A8.2 and the same earlier controls. The [archive](../results/2026-12-28/composition/README.md) covers 28 HTTP rounds per case, 40 framed rounds, 60 standalone CRUD rounds, 30 steady rounds and 33 checked IR emissions per mode and module. The network driver uses private socket pairs and in-memory storage. Standalone builds include linking with the prebuilt transport or Rust dependencies.

```sh
python3 -B performance/universality/composition.py network
python3 -B performance/universality/composition.py application
python3 -B performance/universality/composition.py cost
python3 -B performance/universality/composition.py builds
```

## A8.4 reuse and cost

A8.4 is now the native default. The archived runs used the previous PURO default. To reproduce them with their original scripts, use the pre-promotion revision `c9201ca` and the recorded controls. For a direct comparison with today's compiler, run it once without a selector and once with `CLUST_SEMANTIC=off`. Leave `CLUST_SEMANTIC_CACHE` unset for both runs.

The [A8.4 comparison](../results/2026-12-28/reuse/README.md#todo-backend) uses the [same setup](../universality/README.md#a84-reuse-and-cost) as the CPU and graph measurements. Run the following actions separately and serially on the measurement host. The last command also measures the impact of a Todo edit on checked emission with the optional LIRA cache.

```sh
python3 -B performance/universality/reuse.py network
python3 -B performance/universality/reuse.py application
python3 -B performance/universality/reuse.py cost
python3 -B performance/universality/reuse.py builds
python3 -B performance/universality/reuse_edits.py
```

## Object-oriented Todo

The [object application](objects/README.md) implements the collection API with a controller, a service, repository and writer interfaces, and an array of Todo models. The [paired study](../results/2026-12-29/todo-objects/README.md) also tests the same service on the concurrent P0 host against the original Clust server, Rust Hyper and standalone ARM64.
