# Todo Backend with LIRA, SEAL and ARCO

27 December 2026 · [Reproduction](../../../todo/README.md#lira-seal-and-arco-on-todo) · [Compiler design](../../../../docs/semantic-planning.md#lira-seal-and-arco) · [Runtime choices](../../../../docs/native-compiler-checkpoints.md#decisions-on-26-december-2026)

**A3 and the previous PURO compiler produced byte-identical concurrent Todo servers.** At 1,024 active streams the within-round throughput difference was −0.32% [−2.24%, +2.04%]. There is no measurable compiler gain here. An independent experiment with the optional R12 service reached 966,169 requests/s using either compiler. The improvement came from changing the runtime and storage configuration.

## Default runtime at 1,024 streams

Each process pair ran 917,504 measured HTTP/1.1 requests after priming every connection. A cycle created an item, read it, changed its completion flag and title, read the new state, deleted the item and verified a missing read. All six modes ran in each of 12 rounds. The last column gives the paired percentage change in A3 throughput relative to the row. The [CSV](http.csv) also gives p95 and paired changes in p99. The [raw observations](http.json) include executable hashes and handler diagnostics.

| Server | Requests/s | p50, ms | p99, ms | Server CPU, ms | Peak RSS, MiB | A3 vs row [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Clust A3 | 624,236 | 1.650 | 1.885 | 1,494.9 | 15.20 | Reference |
| Clust PURO | 625,495 | 1.646 | 1.871 | 1,491.0 | 15.20 | -0.32% [-2.24, +2.04] |
| Clust COLI-only | 417,209 | 2.456 | 2.759 | 2,225.7 | 15.24 | +49.62% [+47.06, +51.21] |
| Rust Hyper | 438,681 | 2.330 | 2.623 | 2,117.1 | 28.55 | +41.89% [+39.76, +44.76] |
| Standalone ARM64 | 887,765 | 1.152 | 1.206 | 925.0 | 7.83 | -29.71% [-30.39, -28.82] |
| Hyper + ARM64 codec | 456,173 | 2.243 | 2.482 | 2,038.5 | 28.48 | +37.38% [+35.04, +39.94] |

The native server uses Clust HTTP and JSON handlers, the Rust implementation of Clust's native I/O runtime and an in-memory adapter. Both PURO builds use R345c with the same scheduler, store and send policy. COLI-only selects the ordinary scheduler and handlers compiled with PURO disabled. Its difference includes both handler and runtime choices. Rust Hyper runs Tokio on one thread with Serde. The Hyper + ARM64 row changes the codec while retaining Hyper. The [standalone ARM64 server](../../../todo/async_pg/server.s) owns its event loop and accepts the narrower trusted grammar of the benchmark.

The A3 explanations showed eight functions with logical candidates and one with a range candidate. The combined [HTTP](../../../todo/async_pg/http.cl) and [JSON](../../../todo/async_pg/codec.cl) handler module had no new emitted rewrite. Its IR matched frozen PURO, current default and V3. The compiled handler objects and final binaries matched between A3 and frozen PURO. We kept both timing slots to estimate variation. All seven A3 vs PURO throughput intervals include zero.

### Read-only traffic

Each connection had a seeded item and one verified read before timing. Each sample measured 229,376 GET requests. The client verified deletion after timing.

| Server | Requests/s | p50, ms | p99, ms | Server CPU, ms | Peak RSS, MiB | A3 vs row [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Clust A3 | 629,502 | 1.623 | 1.686 | 384.8 | 15.12 | Reference |
| Clust PURO | 639,100 | 1.608 | 1.666 | 379.3 | 15.14 | -2.07% [-3.24, +0.57] |
| Clust COLI-only | 425,189 | 2.393 | 2.463 | 560.5 | 15.10 | +47.64% [+44.53, +49.57] |
| Rust Hyper | 483,398 | 2.112 | 2.261 | 498.9 | 28.48 | +30.15% [+28.99, +31.59] |
| Standalone ARM64 | 881,345 | 1.164 | 1.196 | 238.7 | 7.83 | -28.50% [-29.61, -28.02] |
| Hyper + ARM64 codec | 492,343 | 2.077 | 2.217 | 489.9 | 28.45 | +27.83% [+26.73, +28.82] |

### Short CRUD trace at different loads

Median requests/s over 7,168 checked responses per sample. At 1,024 streams this covers just one cycle per stream. Use the longer run above for sustained throughput. A3 trailed Hyper at one stream and led from 16 streams onward on the tested inputs. The earlier [short trace](../../2026-12-25/puro-round2/README.md#todo-in-memory) used a different runtime configuration. Its ARM64 column was a codec hosted by Hyper.

| Streams | Clust A3 | Clust PURO | Clust COLI-only | Rust Hyper | Standalone ARM64 | Hyper + ARM64 codec |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 111,323 | 110,918 | 108,844 | 140,432 | 158,574 | 201,771 |
| 16 | 561,286 | 561,182 | 394,817 | 414,528 | 795,474 | 425,573 |
| 64 | 609,257 | 612,215 | 428,456 | 465,020 | 920,676 | 479,833 |
| 256 | 625,918 | 624,772 | 421,706 | 463,019 | 909,204 | 478,813 |
| 1,024 | 571,454 | 568,996 | 378,258 | 453,296 | 864,344 | 468,755 |

## Optional R12 service

A separate run used the same long CRUD input and 12 rotating rounds. The [R12 configuration](../../../specializations/README.md) combines R7, R8, R9 and R11 with a paged key index and response borrowing. It changes the application and runtime together. The compiler does not automatically select this service. See the [samples and hashes](r12.json) and [medians](r12.csv).

| Server | Requests/s | p50, ms | p99, ms | Server CPU, ms | Peak RSS, MiB | R12 vs row [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Clust R12, A3 and PURO | 966,169 | 1.055 | 1.164 | 967.9 | 13.80 | Reference |
| Clust R345c, A3 | 620,391 | 1.661 | 1.888 | 1,499.0 | 15.16 | +55.81% [+52.02, +57.30] |
| Rust Hyper | 438,302 | 2.329 | 2.621 | 2,121.6 | 28.54 | +121.09% [+117.46, +123.54] |
| Standalone ARM64 | 886,835 | 1.154 | 1.199 | 926.2 | 7.83 | +9.07% [+8.04, +9.81] |

A3 proved two reads in `borrowedResponse` and one in the binary-protocol helper `weight`. Only HTTP was timed. The A3 and PURO LLVM modules differed, but Clang produced identical handler objects and both linked servers had the same hash. This series timed one copy. R12 achieved 9.07% more throughput than standalone ARM64 [8.04%, 9.81%] while using more server CPU and peak RSS. The comparison with default R345c uses the control in this same series.

## Separate application replay

[The sequential application](../../../todo/clust/main.cl) implements request parsing, routing, JSON validation and storage in Clust. It uses [buffered C transport](../../../todo/transport.c) for standard streams. The two controls here are the [standalone Hyper program](../../../todo/axum/src/hyper_server.rs) using Tokio standard I/O and a [handwritten assembly replay](../../../todo/direct.s) accepting canonical frames. These are batch results including process startup and different I/O adapters. They do not predict network performance.

Each CRUD batch contained 10,496 requests with 2,048 creates in groups of 16. The steady batch contained 98,832 requests, retaining 16 items across repeated reads and edits. The runner validated status and JSON against the model, then verified response hashes on every batch after removing the variable Hyper date header. Complete Clust and ARM64 wire outputs matched. The Clust builds also passed malformed request, boundary and 4,096-item capacity checks. See [measurements](replay.csv) and [diagnostics and samples](replay.json).

| Trace | Implementation | Requests/s | Batch, ms | Peak RSS, MiB |
| --- | ---: | ---: | ---: | ---: |
| CRUD | Clust A3 | 2,015,655 | 5.208 | 1.72 |
| CRUD | Clust PURO | 2,239,949 | 4.686 | 1.73 |
| CRUD | Clust COLI-only | 1,757,622 | 5.974 | 1.73 |
| CRUD | Rust Hyper | 48,503 | 216.401 | 4.34 |
| CRUD | Standalone ARM64 | 1,797,101 | 5.841 | 1.61 |
| STEADY | Clust A3 | 4,039,601 | 24.466 | 1.41 |
| STEADY | Clust PURO | 4,120,339 | 23.989 | 1.41 |
| STEADY | Clust COLI-only | 2,914,464 | 33.911 | 1.39 |
| STEADY | Rust Hyper | 52,966 | 1,865.955 | 3.77 |
| STEADY | Standalone ARM64 | 3,364,982 | 29.371 | 1.36 |

The A3 IR differed from PURO and matched V3. Seven checked reads in JSON helpers were proved safe by earlier V rules. The first run used 20 rotating CRUD rounds and ten steady rounds. The two Clust binaries were then [retested](recheck.json) without the other programs using the [same requests and layout](recheck.py). The paired intervals include zero on both inputs. In particular, ratios of separate batch medians can give a misleading estimate on the short, launch-sensitive trace.

| Trace | Initial A3 vs PURO [95%] | Repeat pairs | A3 req/s | PURO req/s | Repeat A3 vs PURO [95%] |
| --- | ---: | ---: | ---: | ---: | ---: |
| CRUD | -1.64% [-4.84, +0.26] | 60 | 2,303,497 | 2,305,548 | +0.08% [-0.38, +0.55] |
| STEADY | -1.32% [-3.78, +0.11] | 32 | 3,873,829 | 3,979,602 | -0.29% [-1.68, +0.75] |

## Cost of compilation

The [emission study](replay.json) measured each selector on the same input path with checked overflow. It used 16 rotating rounds after warmup and verified every output hash. The clock includes process launch and writing LLVM IR. It excludes Clang and linking. Compare current PURO and A3 to isolate the selector. The archived executable also has a different bootstrap build.

| Input | Compiler | LLVM emission, ms | Peak RSS, MiB | Time vs current PURO [95%] |
| --- | ---: | ---: | ---: | ---: |
| Async handlers | Frozen PURO | 49.946 | 22.53 | — |
| Async handlers | Current CLI, PURO | 51.107 | 26.34 | — |
| Async handlers | Current CLI, A3 | 51.277 | 26.43 | +0.25% [-0.06, +0.59] |
| Async handlers | Current CLI, COLI-only | 49.282 | 26.00 | — |
| Full application | Frozen PURO | 76.962 | 26.40 | — |
| Full application | Current CLI, PURO | 78.704 | 31.27 | — |
| Full application | Current CLI, A3 | 78.949 | 31.37 | +0.16% [+0.02, +0.63] |
| Full application | Current CLI, COLI-only | 76.131 | 30.99 | — |

## Measurement details

- macOS 26.6.2 arm64, Apple Clang 21.0.0, Rust 1.100.0. The workspace was based on `15be012` with U, V and A changes present. Frozen PURO is pinned by the [five-kernel study](../architecture/a3.json). Application builds used release optimization and checked arithmetic.
- One server owner and one verifying client ran in separate processes on preconnected Unix stream socket pairs with at most one outstanding request per connection. The test excluded TCP setup, TLS, network delay and PostgreSQL. Local TCP bind was unavailable on this host. The main and R12 runs checked 85,155,840 and 44,040,192 timed HTTP responses respectively.
- The [client](../../../todo/async_pg/src/load.rs) checked the expected status, JSON content type and body bytes on every reply. Latency ends after reading the body. Throughput includes client validation. Server CPU time and peak resident memory cover the entire server process including startup, priming and shutdown. Memory values are MiB. CPU time is per sample.
- Each mode occupied every position equally often within a case. Medians summarize samples. Percentage changes are medians of ratios within a round, with 95% intervals from 5,000 deterministic paired bootstrap resamples. Intervals describe this host and input. Rates in the tables are rounded to the nearest whole request per second.
