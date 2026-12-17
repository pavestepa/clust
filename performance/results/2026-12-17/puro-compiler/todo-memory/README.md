# Todo with process-local storage

18 December 2026 · macOS arm64 · [Reproduction script](../../../../puro-compiler/todo_memory.py) · [All medians and paired intervals](summary.csv)

**PURO reduced batch time per request from 312 to 203 ns on a full CRUD workload.** On repeated reads and edits the change was 287 to 181 ns. These are rates for an in-process byte stream. The benefit decreased with socket I/O and did not clearly exceed noise on a single loopback TCP connection.

## Application work in memory

The [Clust application](../../../../todo/clust/main.cl) parses HTTP headers, validates JSON, routes the request, stores and changes records, and formats the reply. The main entry and application logic run unchanged. There are no prerecorded database responses. The comparison uses the direct P9 + P10 + P11 compiler with target planning off for COLI and on for PURO. The frozen P14 launcher selected P10 + P11 and generated the same optimized IR on this input.

| Implementation | CRUD requests/s | CRUD ns/request | Repeated reads and edits/s | Repeated ns/request |
| --- | ---: | ---: | ---: | ---: |
| Clust COLI only | 3,208,295 | 311.69 | 3,483,384 | 287.08 |
| Clust PURO | 4,914,924 | 203.46 | 5,511,746 | 181.43 |
| Synchronous Rust | 2,633,745 | 379.69 | 2,882,418 | 346.93 |
| Handwritten ARM64 | 3,789,826 | 263.86 | 4,274,076 | 233.97 |

- [CRUD](crud.json) has 10,496 requests including 2,048 creates, reads, title and flag updates, lists, deletes and checks for missing rows. [Repeated reads and edits](steady.json) has 98,832 requests on 16 live records including periodic lists.
- The [memory adapter](../../../../puro-compiler/todo_memory_io.c) replaces the two OS read and write calls in the existing buffered transports. It preloads the requests and reserves and touches the response buffer. Timing runs from the first input copy to the final output copy. Startup, disk I/O, socket I/O and verification are outside the timer. The adapter compares every byte with a reference validated against the independent status and JSON model. The expected output is used only for validation and to bound the output buffer.
- Twenty-four paired rounds follow one untimed round per implementation and workload. The median within-round speedup over COLI was 1.55× on CRUD and 1.59× on repeated reads and edits. PURO won every pair. The two tables of independent medians and the paired ratios use different aggregation orders.
- The [synchronous Rust control](../../../../todo/sync.rs) shares the C transport and uses httparse, Serde and the Rust store. Clust retains validated title bytes in fixed-size rows. Rust decodes and reserializes titles. The [ARM64 replay](../../../../todo/direct.s) has its own byte-at-a-time header scan and assumes trusted canonical input. These controls compare specific implementations. Only COLI versus PURO holds the whole application source constant.
- [Build diagnostics](build.json) recorded six bounded byte operations and four optimized IR calls to memchr for PURO. Both Clust variants made 39 vector allocation requests covering 535,024 bytes with 271,616 live at peak and zero outstanding at exit. The counters cover Clust vectors in a separate run. They do not measure total process memory.

## Socket tests

The [concurrent driver](../../../../todo/socket_bench.py) runs a separate server and client on preconnected Unix stream sockets. Each stream has one outstanding request. A seven-request cycle creates, reads, updates the done flag and title, reads again, deletes and checks for a 404. One cycle per stream warms the server before timing. The client verifies every response. The server checks its map is empty at shutdown.

The native variant uses the Clust HTTP and JSON handlers, the Rust adapter, kqueue, the Clust runtime and a process-local Rust map. Hyper and Axum use Tokio and a separate in-memory map implementation. Hosted ARM64 replaces only the JSON codec under Hyper. These rates include scheduling, copies and client overhead. They are local socket measurements.

### Standard sweep

Fourteen balanced rounds of 4,096 cycles per sample. Values are median requests per second. [Raw samples](sockets.json) also include both Clust codecs hosted under Hyper.

| Streams | Native COLI | Native PURO | Rust Hyper | Paired PURO gain over COLI |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 107,979 | 108,468 | 132,640 | 1.0% |
| 16 | 368,136 | 394,298 | 420,270 | 7.4% |
| 64 | 419,008 | 449,600 | 467,039 | 7.2% |
| 256 | 412,837 | 442,744 | 465,821 | 7.4% |
| 1,024 | 392,890 | 416,166 | 431,379 | 7.0% |

### Extended run at 1,024 streams

The [longer run](long.json) uses 32,768 cycles per sample, or 224 requests per stream. After variability in the first ten rounds, the entire ten-round schedule was repeated. All twenty rounds enter these medians. RSS is each server's process high-water mark including its test harness. The client runs separately.

| Server | Requests/s | p99 ms | Peak RSS MiB |
| --- | ---: | ---: | ---: |
| Native COLI only | 399,159 | 3.25 | 15.18 |
| Native PURO | 428,901 | 3.06 | 15.23 |
| Rust Hyper | 428,007 | 3.13 | 32.56 |
| Hyper with ARM64 JSON | 444,088 | 3.12 | 28.38 |
| Rust Axum | 296,481 | 4.37 | 35.58 |

PURO gained 6.93% in paired throughput over COLI (interval +5.65% to +8.54%). Relative to Hyper the change was −0.25% (−1.32% to +0.74%). Hyper memory readings clustered around 28.5 and 36.6 MiB, so the median falls between those groups. Native COLI and PURO used nearly the same memory. Most of the memory difference against Hyper follows the server implementation.

### One loopback TCP connection

The [TCP run](tcp.json) uses the original sequential services, actual loopback TCP, one outstanding request and a Python client validating each response. Ten rounds measured 10,414 requests per sample after 82 warm-up requests. Medians were 38,245 requests/s for COLI, 38,384 for PURO, 37,657 for synchronous Rust, 34,172 for Hyper and 33,191 for Axum. The paired change from COLI to PURO was +0.21% (−1.98% to +2.25%). Client processing and per-request I/O dominate this test.

## Verification and reproduction

Across all series the runner validated 49,136,636 timed requests. This includes the [ordinary stdin/stdout replay](replay.json) with launch and file costs. That separate check preserved the order between Clust modes. Stream batching differs across frameworks, so use the concurrent tests for Hyper and Axum comparisons. The Clust and synchronous Rust executables also passed invalid input, header boundary and record limit tests.

Each table uses separate medians. Paired comparisons use the median of within-round throughput ratios. The intervals use distribution-free order statistics with at least 95% nominal coverage assuming independent rounds. Shared system load, multiple comparisons and the decision to repeat the long schedule make them descriptive. In the CSV, zero clients means no socket. The CPU column in the memory tests covers only the timed region. The socket and TCP CPU columns include the server's whole lifetime.

Use the [P14 prerequisites](../p14/README.md#reproduction) on Apple Silicon with the offline Cargo cache for both Todo crates and local libpq development files. The async test crate links libpq but the in-memory test endpoints never connect to a database. From the project root, choose unused work and result directories for a new run.

```sh
export TODO_MEM_WORK="$(mktemp -d "$PWD/target/puro-compiler/todo-memory.XXXXXXXX")"
export TODO_MEM_RESULTS="$TODO_MEM_WORK/results"
python3 -B performance/puro-compiler/todo_memory.py all
```

The individual steps are `sockets`, `longer`, `sequential`, `tcp` and `summarize`. The last step checks saved sample order, counts, source hashes and output relationships and rebuilds the summary.
