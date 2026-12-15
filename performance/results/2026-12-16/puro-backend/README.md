# PURO on the Todo HTTP backend

**16 December 2026 · Apple Silicon · macOS 26.6.2 · Rust 1.100.0 · Apple Clang 21.0.0**

**The clearest improvement over the previous PURO is build time.** Compiling the standalone application took 369 ms, down from 710 ms. The current native backend used less server memory than either Rust service at each tested concurrency. It fell short of Hyper at one and 64 streams in the first series. Throughput changes versus the preceding optimizer were inconclusive across all five concurrency levels.

[Reproduction guide](../../../todo/README.md#checked-todo-comparison-without-a-listener) · [Server runs](sockets.json) · [Longer runs](scratch.json) · [Vector probe](allocations.json) · [Builds and replay](backend.json)

**Live follow-up.** The [TCP and PostgreSQL benchmark](live/README.md) verified 5,160,960 timed requests across 180 samples. At 1,024 clients native PURO reached 117,700 req/s with 15.98 MiB server RSS, compared with Hyper at 107,505 req/s and 39.27 MiB. The bounded buffer control fell behind stock PURO at this load. Keep the two experiments separate.

## Concurrent HTTP

The [runner](../../../todo/socket_bench.py) created one Unix socket pair per persistent connection and handed the two ends to separate server and client processes. The environment denied binding listeners. These runs cover HTTP framing, routing, JSON and state changes against in-memory test storage. TCP, connection establishment, PostgreSQL, disk durability and production saturation remain unmeasured.

Each cell shows **thousands of requests per second / peak server RSS in MiB**. Both are medians over 16 rotating rounds of 28,672 measured requests per implementation and concurrency level.

| Connections | Previous PURO | Current off | Current PURO | Rust Hyper | Rust Axum |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 108.3 / 7.39 | 107.8 / 7.41 | 107.7 / 7.42 | 132.0 / 8.06 | 102.2 / 8.14 |
| 16 | 401.5 / 7.55 | 389.2 / 7.54 | 410.4 / 7.55 | 419.6 / 8.59 | 297.6 / 8.66 |
| 64 | 453.3 / 8.03 | 421.8 / 8.02 | 451.8 / 8.02 | 473.7 / 9.98 | 321.5 / 9.99 |
| 256 | 445.2 / 9.55 | 415.4 / 9.54 | 445.8 / 9.54 | 465.4 / 15.33 | 318.5 / 15.12 |
| 1,024 | 421.5 / 15.23 | 390.0 / 15.16 | 417.9 / 15.14 | 407.9 / 36.55 | 285.3 / 35.55 |

The native process runs Clust HTTP and JSON handlers on the Clust continuation runtime with kqueue. Its driver and test store are implemented in Rust. Hyper and Axum use a current-thread Tokio executor and Serde. Each implementation has a process-local map. The native driver owns the store on one thread. The Tokio services share it through a mutex. Differences across these stacks include buffering, synchronization, validation, allocation and scheduling. Comparing current PURO with current off isolates planning. Comparing current PURO with the preceding PURO compiler tests the update.

The client uses one outstanding request per stream. It validates status, JSON content type, declared length and exact response bytes for creation, read, two updates, another read, deletion and a missing read. Each connection owns a separate ID. The measured interval starts after one warm-up cycle per connection and ends at the last client completion. One complete process run per variant and level is discarded before rotating the order. The total measured workload for this series was 18,350,080 requests across eight variants. Server RSS and CPU cover the server's whole lifetime including setup, warm-up, test harness and shutdown. Socket buffers in the kernel and memory of the client are outside this RSS.

### Tail latency and uncertainty

The latency columns show the median of each run's p99 in microseconds. The last columns show paired throughput ratios and sign-test intervals. Higher throughput ratios favor current native PURO.

| Connections | PURO p99 | Hyper p99 | Axum p99 | PURO / previous | PURO / Hyper |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 15.04 | 13.60 | 15.94 | 0.995 [0.937, 1.013] | 0.780 [0.726, 0.841] |
| 16 | 91.60 | 48.60 | 65.40 | 1.040 [0.982, 1.098] | 0.974 [0.955, 1.021] |
| 64 | 168.27 | 231.46 | 340.31 | 0.997 [0.985, 1.014] | 0.952 [0.938, 0.959] |
| 256 | 646.98 | 678.27 | 972.90 | 1.001 [0.991, 1.006] | 0.956 [0.940, 1.024] |
| 1,024 | 3,208.83 | 3,263.12 | 4,406.48 | 1.005 [0.939, 1.079] | 0.990 [0.944, 1.212] |

At 1,024 streams PURO's median rate exceeded Hyper by 2.5% and its median RSS was 58.6% lower. The paired speed interval includes 1.00. At 16 streams the native p99 exceeded both Rust services despite the throughput advantage over Axum. A one-sided guarantee of Rust parity fails on this workload.

Pair observations by round within a load, compute the rate ratio in each pair and sort the 16 ratios. The interval spans entries 4 through 13, with nominal coverage of 97.87% for an independent continuous population median. Ratios of separate medians can differ from paired medians. Thermal state and scheduling can correlate samples. Intervals describe individual comparisons without a multiple-testing adjustment.

### Same Hyper host

The additional controls change only the JSON codec inside the shared Hyper service. Throughput in thousands of requests per second follows. The assembly codec assumes the canonical corpus. The separate standalone assembly replay below implements a larger part of the application.

| Connections | Clust off | Clust PURO | Rust Serde | AArch64 codec |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 131.1 | 131.4 | 132.0 | 189.7 |
| 16 | 398.2 | 401.2 | 419.6 | 438.0 |
| 64 | 441.3 | 444.0 | 473.7 | 492.6 |
| 256 | 435.4 | 442.5 | 465.4 | 487.7 |
| 1,024 | 357.5 | 362.2 | 407.9 | 444.4 |

At 1,024 connections the shared host with the PURO codec consumed 36.52 MiB versus 36.55 MiB with Serde. Most of the native service's memory advantage disappears when both use the same host. The results do not isolate one specific runtime or compiler mechanism as its cause.

## Buffer reuse experiment

The [allocation probe](../../../todo/allocations.c) observed 2,665 vector allocation or growth calls on 455 requests for each of the three native Clust modes. This is **41 calls per seven-request cycle**. Each mode requested 184,340 bytes cumulatively, at most 255 payload bytes at a time and zero live bytes on exit. These figures exclude Rust allocations, allocator metadata and retained pages.

The native [HTTP entry point](../../../todo/async_pg/http.cl) creates input, body and header vectors during individual calls. The [JSON entry point](../../../todo/async_pg/codec.cl) creates input and output vectors. The old and new optimizers both select six bounded byte operations and the same two inlining sites in the combined native handler. The newer IR checks an eight-byte prefix before its search fallback. Neither version reuses these vectors across requests.

A second series used 16,384 seven-operation cycles, 114,688 timed requests per process and 12 rotating rounds per load. Its six variants used the same compiler and server binary hashes as the first series wherever they overlapped. A separate [bounded C control](../../../todo/scratch.c) redirects Clust vector storage requests in the native PURO handler to four reusable, aligned 4 KiB slots. Every vector still requests storage, copies its input and releases its slot. Exhaustion, unsupported sizes, invalid releases or a nonempty pool on exit abort the run. Only the single-threaded test handler uses this control. It does not change the default compiler or runtime.

### Longer runs

Across all six variants the second series validated 24,772,608 timed requests. Rates below are thousands of requests per second. The RSS and p99 columns give the same run's median server peak and median of per-process p99 values. The previous and off columns refer to native Clust modes.

| Connections | Variant | Rate | RSS, MiB | p99, µs |
| ---: | --- | ---: | ---: | ---: |
| 1 | Previous PURO | 107.7 | 7.41 | 15.10 |
| 1 | Current off | 106.9 | 7.41 | 15.23 |
| 1 | Current PURO | 108.5 | 7.41 | 13.42 |
| 1 | PURO + test slots | 109.6 | 7.30 | 14.27 |
| 1 | Rust Hyper | 131.6 | 8.07 | 12.92 |
| 1 | Rust Axum | 102.0 | 8.13 | 16.17 |
| 64 | Previous PURO | 445.9 | 8.04 | 169.96 |
| 64 | Current off | 416.7 | 8.02 | 186.81 |
| 64 | Current PURO | 451.6 | 8.00 | 166.94 |
| 64 | PURO + test slots | 491.2 | 7.85 | 159.31 |
| 64 | Rust Hyper | 465.6 | 10.00 | 233.17 |
| 64 | Rust Axum | 325.1 | 9.98 | 337.62 |
| 1,024 | Previous PURO | 430.2 | 15.20 | 3,123.83 |
| 1,024 | Current off | 408.6 | 15.18 | 3,125.46 |
| 1,024 | Current PURO | 432.0 | 15.17 | 3,013.75 |
| 1,024 | PURO + test slots | 471.1 | 14.95 | 2,651.77 |
| 1,024 | Rust Hyper | 436.4 | 36.55 | 3,096.46 |
| 1,024 | Rust Axum | 298.9 | 35.55 | 4,261.15 |

The paired median ratios below use the 3rd and 10th sorted ratios of 12 rounds as interval endpoints, giving nominal coverage of 96.14% under the same sign-test assumptions.

| Connections | PURO / previous | PURO / Hyper | Slots / PURO | Slots / Hyper |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 1.008 [0.978, 1.022] | 0.825 [0.763, 0.854] | 1.011 [0.987, 1.033] | 0.837 [0.729, 0.857] |
| 64 | 1.008 [0.979, 1.021] | 0.973 [0.956, 1.024] | 1.089 [1.072, 1.116] | 1.057 [1.041, 1.107] |
| 1,024 | 1.009 [0.961, 1.066] | 1.011 [0.980, 1.023] | 1.088 [1.017, 1.124] | 1.084 [1.052, 1.139] |

**Buffer reuse helped under concurrency.** At 64 and 1,024 streams the control gained about 9% in paired throughput over regular PURO. At one stream the interval includes no gain. At 1,024 streams the stock native backend and Hyper changed order between series. Both comparisons are inconclusive. The short-series Hyper advantage at 64 streams was less clear in the longer series. Across both series only the single-stream deficit against Hyper was consistent and separated from parity.

### One connection by operation

The [longer-run samples](scratch.json) contain p50 and p99 per operation. The table shows medians of the 12 p50 values in microseconds on the one-stream run.

| Operation | PURO | PURO + test slots | Hyper | Axum |
| --- | ---: | ---: | ---: | ---: |
| Insert | 8.94 | 8.83 | 7.60 | 8.92 |
| Read | 9.08 | 9.12 | 7.73 | 8.88 |
| Update done | 8.92 | 8.85 | 8.15 | 9.50 |
| Update title | 9.06 | 8.92 | 8.06 | 10.15 |
| Read updated | 9.10 | 9.08 | 7.85 | 8.88 |
| Delete | 9.02 | 8.92 | 7.92 | 8.56 |
| Read missing | 8.94 | 8.92 | 5.94 | 8.31 |

The largest single-stream p50 difference was the missing read, which has no JSON request body. Profile receive readiness, handler entry and reply submission on that path before assigning the gap to JSON decoding. The buffer control changes allocation, growth and memory locality together. It cannot establish the isolated cost of any one instruction or allocator call.

A compiler implementation would need a COLI proof that scratch storage stays local, has no observable identity and is dead before a yield or reentrant call. PURO could then reuse capacity with an ordinary allocation path for larger inputs or unproven lifetimes. The test control has fixed bounds and a single owner. Deploying it directly in a general runtime would break those assumptions.

## Application builds

The [checked build runner](../../../todo/backend_bench.py) measured the standalone [Clust application](../../../todo/clust/main.cl) and the [synchronous Rust implementation](../../../todo/sync.rs) using the same prebuilt C transport. Rust uses locked httparse, memchr and Serde dependencies from the Axum project and the same Rust domain model. The two Clust modes use the same release compiler with planning disabled or enabled. The previous binary comes from the earlier working tree. All JSON files record compiler hashes and the base revision. The base revision alone cannot reconstruct either uncommitted compiler.

Twelve rotated build pairs followed a warm-up pair per variant. Each clean build removes application outputs and each edited build lowers the creation limit from 4,096 to 4,095. Both outputs were checked with 4,097 creations during warm-up. Input writing, dependencies, transport compilation and compiler construction are outside the timer. The release commands enable overflow checks, include optimization and linking, and do not use persistent incremental compilation. Rust fallback is disabled for Clust. These times cover a standalone application with dependencies cached. Full Cargo builds of the async services are a separate question.

| Application | Clean ms ± MAD | Edited ms ± MAD | Clean peak RSS, MiB | Edited peak RSS, MiB |
| --- | ---: | ---: | ---: | ---: |
| Previous PURO | 710.45 ± 23.10 | 694.58 ± 5.17 | 60.59 | 60.70 |
| Current off | 336.26 ± 2.31 | 347.27 ± 4.13 | 59.43 | 59.58 |
| Current PURO | 368.97 ± 5.64 | 370.40 ± 5.46 | 60.96 | 61.09 |
| Rust sync | 335.92 ± 6.10 | 330.06 ± 10.07 | 135.95 | 135.96 |

MAD denotes the median absolute deviation. Compiler RSS is the largest direct-child high-water mark in a build. It may miss separate linker or worker processes. Current PURO reached 1.10× and 1.07× the off build times, and 1.10× and 1.12× Rust on clean and edited builds respectively. Each ratio is under the project's 1.50× ceiling.

### Where compilation time went

| Stage, median ms | Previous PURO | Current off | Current PURO |
| --- | ---: | ---: | ---: |
| Emit LLVM, wall | 414.35 | 69.81 | 70.79 |
| Clang optimization and linking, wall | 292.89 | 266.57 | 297.98 |
| COLI, internal | 137.41 | 11.87 | 11.88 |
| Final MIR verification, internal | 12.77 | 3.60 | 3.74 |
| PURO planner, internal | 0.35 | disabled | 0.33 |

Internal timers came from separate diagnostic runs and nest inside emission. Medians need not sum to the end-to-end median. The measured reduction in COLI explains part of the 344 ms reduction in emission. Several changes landed together, so no single change can claim the entire difference. Clang now accounts for about 81% of clean application time. A useful next experiment is to profile LLVM passes and correlate costs with the expanded byte paths. Removing the planner's own 0.33 ms cannot close the remaining gap.

## Sequential HTTP replay

These rates come from complete process replays over files. They include startup, parsing, state updates, serialization and writing responses. Batching and standard-stream scheduling differ by implementation. The results answer a different question from socket throughput. In particular, Hyper over joined standard streams performed much more slowly than Hyper over sockets.

| Implementation | Mixed CRUD, ms | Mixed RSS, MiB | Steady, ms | Steady RSS, MiB |
| --- | ---: | ---: | ---: | ---: |
| Previous PURO | 5.723 | 1.734 | 27.170 | 1.406 |
| Current off | 7.132 | 1.734 | 37.780 | 1.391 |
| Current PURO | 5.771 | 1.734 | 27.073 | 1.406 |
| Rust sync, same C transport | 7.681 | 2.078 | 43.750 | 1.781 |
| Rust Tokio replay | 9.927 | 2.375 | 57.586 | 2.125 |
| AArch64 canonical frames | 6.342 | 1.609 | 32.841 | 1.359 |
| Rust Hyper over standard streams | 224.661 | 4.328 | — | — |
| Rust Axum over standard streams | 236.351 | 4.688 | — | — |

The first corpus exercises 10,496 operations including list, delete, 404, escaped titles and Unicode. The second keeps 16 rows live through 98,832 operations. The two implementations sharing the C transport validate the tested grammar but store titles differently. Clust keeps encoded tokens in fixed-width rows. Rust uses owned strings and serializes through Serde. The assembly and Tokio replay controls use narrower grammars.

Each variant has 24 rotated measurements and a discarded warm-up. The first stream was checked against the application model. Every timed stream had to reproduce its digest, removing only Hyper's variable Date header before comparison. The custom transports also had to agree byte for byte. Errors, truncated input, delimiter splits and invalid JSON were checked separately. Analysis-only LLVM matched off, the planned IR contained the expected byte paths, and an independent vector probe observed 39 requests, 271,616 live bytes at peak and zero live bytes on exit for all three Clust modes in mixed CRUD.

## Validation boundary

The release async checks covered 1,024 concurrent in-memory Hyper streams, native framing and validation, fragmented bodies and native pipelined CRUD. A separate native test drained 1,024 actual socket pairs. The [SQL transcript](../../../todo/check_router.py) verified 164 calls per variant including operation, ID and input bytes, plus rejection of two invalid inputs before any driver call. No database performance can be inferred from that transcript. The [separate live run](live/README.md) covers TCP and a disposable PostgreSQL cluster.
