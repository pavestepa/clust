# F2 direct byte transfers

27 December 2026 · [Proof and ABI](../../../../docs/semantic-planning.md#f2-direct-byte-transfers) · [Checkpoints](../../../../docs/native-compiler-checkpoints.md#automatic-service-plans) · [Service procedure](../../../todo/README.md#direct-byte-transfers) · [CPU procedure](../../../universality/README.md#direct-byte-transfers)

**F2 reached 993,044 checked CRUD requests/s at 1,024 concurrent streams.** The paired change was +9.57% against the previous F1 service, +2.45% against manual R12 and +12.93% against the standalone ARM64 server. Median p99 was 1.091 ms. ARM64 still used less CPU time and substantially less memory. The benefit depended on the workload. GET improved by 1.14% over F1 and input-only records lost 1.55% in the main comparison.

The compiler derives a second entry point from the same Clust source as F1. The host can bind one immutable input and up to two private destination slices. HTTP, the codec and the weighted checksum all qualified. No handwritten direct handler or stream trial was enabled for F2. The only binding in this study is the in-memory test adapter. Default PURO and R345c selection stay unchanged.

## Concurrent Todo

The Darwin ARM64 client and server use preconnected Unix socket pairs and the same verified request subset. The service uses one owner and in-memory storage. These results exclude TCP, TLS and database waits. The standalone assembly server has a narrower grammar. Hyper uses Tokio and Serde. The Hyper + ARM64 case changes the codec within Hyper. Manual R12 uses the historical combination of direct byte access, framed scheduling and a fixed index. The earlier A3 and PURO binaries match byte for byte and share one timing slot.

Each row reports medians of 16 rotating rounds following warm-up. CPU covers the server process. RSS is its peak resident memory. Percentage changes are medians of within-round ratios with paired 95% bootstrap intervals over 5,000 resamples. They can differ from ratios of marginal medians. Intervals describe these samples on this host. They do not account for multiple comparisons or different machines.

### CRUD

Each sample covers 917,504 requests including insert, read, two updates, reread, delete and a missing read.

| Server | Requests/s | p50, ms | p99, ms | CPU, ms | RSS, MiB | F2 vs row [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| F2 | 993,044 | 1.029 | 1.091 | 942 | 13.82 | Reference |
| F1 | 906,238 | 1.110 | 1.310 | 1,032 | 14.03 | +9.57% [+9.15, +9.91] |
| Manual R12 | 967,092 | 1.051 | 1.157 | 968 | 13.79 | +2.45% [+1.81, +2.92] |
| A3 / previous PURO | 617,737 | 1.675 | 1.914 | 1,509 | 15.19 | +60.90% [+57.64, +62.09] |
| COLI-only | 412,699 | 2.485 | 2.797 | 2,251 | 15.26 | +140.52% [+138.83, +141.89] |
| Rust Hyper | 435,783 | 2.347 | 2.649 | 2,134 | 28.53 | +127.80% [+125.91, +130.64] |
| Standalone ARM64 | 878,912 | 1.163 | 1.227 | 933 | 7.83 | +12.93% [+11.74, +13.69] |
| Hyper + ARM64 codec | 449,102 | 2.277 | 2.538 | 2,071 | 28.48 | +120.22% [+119.18, +122.82] |

### GET

Each sample covers 229,376 reads of pre-seeded rows. The client also checks deletion after timing.

| Server | Requests/s | p50, ms | p99, ms | CPU, ms | RSS, MiB | F2 vs row [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| F2 | 989,455 | 1.032 | 1.072 | 248 | 13.76 | Reference |
| F1 | 977,545 | 1.045 | 1.076 | 252 | 13.96 | +1.14% [+0.53, +2.32] |
| Manual R12 | 973,799 | 1.049 | 1.082 | 252 | 13.75 | +1.65% [+0.85, +2.55] |
| A3 / previous PURO | 621,519 | 1.637 | 1.722 | 390 | 15.14 | +58.85% [+57.03, +60.63] |
| COLI-only | 420,764 | 2.418 | 2.509 | 567 | 15.05 | +135.59% [+133.23, +136.89] |
| Rust Hyper | 480,004 | 2.124 | 2.255 | 503 | 28.49 | +106.82% [+105.68, +107.73] |
| Standalone ARM64 | 877,008 | 1.165 | 1.208 | 240 | 7.83 | +12.98% [+12.43, +14.02] |
| Hyper + ARM64 codec | 483,733 | 2.106 | 2.236 | 499 | 28.45 | +105.05% [+103.10, +106.67] |

### F1 rebuilt with the same runtime

The [matched repeat](f2-paired.json) isolates selection of F2 from the runtime update that allows a nonzero send offset. It uses the same release compiler, adapter sources and network runtime for both selectors. Each implementation occupied each position eight times. The comparison includes the generated variant, its guards and the corresponding host binding.

| Case | F1 req/s | F2 req/s | RPS change [95%] | F1 p99, ms | F2 p99, ms | p99 change [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| CRUD | 903,994 | 982,310 | +8.26% [+6.17, +9.32] | 1.320 | 1.149 | -12.86% [-17.26, -8.56] |
| GET | 976,542 | 988,766 | +1.04% [+0.56, +1.72] | 1.080 | 1.072 | -0.99% [-1.58, -0.50] |

### Short CRUD sweep

Each sample covers 7,168 verified requests. These short runs include startup effects. The [full table](f2-http.csv) includes all controls, latencies, CPU time and peak memory.

| Streams | F1 req/s | F2 req/s | F2 vs F1 [95%] | F2 p99, ms | R12 req/s |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 130,154 | 132,650 | +1.78% [+1.06, +2.50] | 0.011 | 131,908 |
| 16 | 777,934 | 839,295 | +7.92% [+7.12, +8.51] | 0.026 | 806,548 |
| 64 | 850,951 | 925,085 | +9.13% [+8.47, +9.82] | 0.090 | 873,878 |
| 256 | 898,985 | 973,126 | +8.08% [+7.55, +8.51] | 0.316 | 953,572 |
| 1024 | 898,484 | 937,270 | +4.43% [+3.59, +5.06] | 1.410 | 940,932 |

## Binary records

An [input-only handler](../../../specializations/records.cl) reduces a framed payload to a weighted checksum. Each sample covers 229,376 checked records on 1,024 streams. The first 12 rounds did not balance all four launch positions. After another warm-up, four additional rounds completed the rotation on the same binaries. All 960 main observations are retained, including 64 record observations. The [raw archive](f2-http.json) records the original and extended runner hashes. The HTTP measurements were already balanced.

| Server | Records/s | p99, ms | RSS, MiB | F2 vs row [95%] |
| --- | ---: | ---: | ---: | ---: |
| F2 | 1,096,130 | 0.981 | 8.39 | Reference |
| F1 | 1,115,176 | 0.952 | 8.50 | -1.55% [-2.19, -1.10] |
| Manual R12 | 1,090,478 | 0.985 | 8.41 | +0.38% [-0.31, +1.44] |
| Queued | 788,304 | 1.590 | 9.53 | +38.74% [+37.73, +39.75] |

The [repeat](f2-records.json) compares fresh F2 and F1 builds against both previously timed binaries over 24 additional rounds. Each executable ran six times in each position.

| Build | Records/s | p99, ms | CPU, ms | New F2 vs row [95%] |
| --- | ---: | ---: | ---: | ---: |
| new-f2 | 1,092,786 | 0.988 | 223.26 | Reference |
| new-f1 | 1,108,460 | 0.968 | 223.24 | -1.41% [-2.23, -0.78] |
| records-f2 | 1,093,236 | 0.988 | 223.49 | -0.13% [-0.35, +0.59] |
| records-f1 | 1,109,768 | 0.962 | 223.29 | -1.43% [-1.78, -1.10] |

The new F2 build lost 1.41% against the new F1 build. The slowdown persisted after rebuilding both with the current runtime. This is a reason to keep the selector experimental.

### Checksum without socket I/O

The [isolated driver](../../../todo/buffer_kernel.c) links the exact uninstrumented F2 object from the record run. It calls both the ordinary export and the direct export, checks the checksum and includes frame setup on every direct call. It uses a prepared input for each length and a minimal C host. Each length has 28 pairs of 65,536 calls, with balanced order. Times below are medians. The last column divides the two medians.

| Bytes | Ordinary, ns | Direct, ns | Ordinary / direct |
| --- | ---: | ---: | ---: |
| 0 | 7.095 | 1.587 | 4.471× |
| 7 | 29.335 | 4.272 | 6.866× |
| 16 | 28.915 | 7.904 | 3.658× |
| 29 | 38.620 | 12.764 | 3.026× |
| 63 | 55.672 | 26.245 | 2.121× |
| 128 | 81.444 | 59.227 | 1.375× |
| 511 | 242.134 | 212.257 | 1.141× |

The [isolated samples](kernel.csv) show less work per call at all seven tested lengths. The difference between the two ABIs in a single object does not identify the cause of the end-to-end regression. The network test also includes Rust frame handling, readiness, scheduling and I/O. None of those costs were isolated individually.

## What stopped being copied

The [diagnostic executable](../../../todo/buffer_probe.c) instruments allocation and free calls in a separate copy of the emitted IR, counts bytes crossing the original callbacks and compares the ordinary and direct ABIs. The counters cover Clust byte vectors and the eliminated transfers only. The timing runs use uninstrumented executables.

| Example | ABI | Vector allocations | Fill calls | Commit calls | Input bytes copied | Output bytes copied |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| header | ordinary | 1 | 1 | 0 | 39 | 0 |
| header | direct | 0 | 0 | 0 | 0 | 0 |
| decode | ordinary | 5 | 1 | 1 | 19 | 5 |
| decode | direct | 0 | 0 | 0 | 0 | 0 |
| response | ordinary | 3 | 1 | 2 | 5 | 116 |
| response | direct | 0 | 0 | 0 | 0 | 0 |
| relay | ordinary | 2 | 1 | 1 | 1024 | 1025 |
| relay | direct | 0 | 0 | 0 | 0 | 0 |
| record | ordinary | 1 | 1 | 0 | 1024 | 0 |
| record | direct | 0 | 0 | 0 | 0 | 0 |

The probe compares return values, scalar metadata and bytes, checks guards around each output and retries with insufficient capacity. It covers lengths 0 through 1,024 for the checksum and unrelated [packet relay](../../../specializations/buffers.cl), and 0 through 256 for escaped HTTP and codec output. Generated functions carry AddressSanitizer instrumentation. The C harness also uses UndefinedBehaviorSanitizer. These tests complement the compiler proof and the foreign contract. They cannot validate an arbitrary external callback implementation.

Writing the actual payload still costs work. The Rust host shifts the small HTTP header next to the body, owns pending writes across backpressure and retains decoded strings stored in rows. A failed private attempt can leave scratch bytes behind. The adapter publishes no part of them and replays the ordinary handler.

## Five CPU workloads

Both forms passed 1,040 oracle cases per module. The two forms contributed 5,000 timed samples across five main inputs, five variations and ten implementations. Each main input has 30 rotating rounds per implementation and each variation has 20. Numbers below are median microseconds per invocation, lower is better. The compiler row measures a graph traversal kernel.

### Primary source

| Workload | F2 | F1 | A3 | PURO | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.0598 | 1.0628 | 1.0596 | 1.3122 | 0.9872 | 0.8853 | 0.8778 |
| ClustMQ | 0.5335 | 0.5317 | 0.5337 | 0.5912 | 1.6990 | 0.5796 | 0.4414 |
| ClustLog | 183.1569 | 180.5130 | 180.0306 | 561.2051 | 181.3079 | 169.3281 | 151.6432 |
| ClustWorld | 5.2468 | 5.2160 | 5.2524 | 164.4085 | 145.9739 | 129.3338 | 129.7684 |
| Compiler graph | 16.7508 | 17.0498 | 16.5088 | 16.3761 | 12.2720 | 10.0966 | 8.7586 |

### Equivalent source

| Workload | F2 | F1 | A3 | PURO | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.0601 | 1.0582 | 1.0607 | 1.3098 | 0.9810 | 0.8732 | 0.8782 |
| ClustMQ | 0.5149 | 0.5148 | 0.5172 | 1.7151 | 1.6617 | 0.5582 | 0.4348 |
| ClustLog | 177.3646 | 177.5358 | 178.1693 | 557.7786 | 175.8144 | 166.6120 | 147.6446 |
| ClustWorld | 5.1857 | 5.2279 | 5.1676 | 163.3617 | 145.2373 | 128.7885 | 129.5858 |
| Compiler graph | 16.3524 | 16.2873 | 16.3814 | 16.2293 | 12.2822 | 9.9848 | 8.6736 |

No F2 offer applied. LLVM IR and object bytes matched F1 exactly in both forms. Small timing differences, including the primary graph result, cannot be attributed to an F2 code change. See [primary](f2.csv) and [equivalent](alt-f2.csv) for S6, U3, V3, intervals, process RSS and all variations.

## Standalone application and compiler cost

The standalone Clust application owns its routing and storage. It uses no binding. It emitted the same LLVM IR as F1 and A3. Each replay validates the first output against the application model and checks output hashes on every subsequent run. The two workloads use 28 and 14 measured rounds respectively.

| Case | F2 req/s | F1 req/s | PURO req/s | COLI req/s | Hyper req/s | ARM64 req/s | F2 vs F1 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| crud | 2,192,866 | 2,222,555 | 2,219,919 | 1,775,267 | 49,345 | 1,884,421 | -0.83% [-2.44, +0.76] |
| steady | 4,052,975 | 4,077,483 | 4,016,613 | 2,840,717 | 54,433 | 3,324,042 | -0.53% [-1.05, +0.49] |

The [compiler study](f2-cost.csv) measured wall time through checked LLVM emission and peak process RSS for the same release compiler. Each of six modes ran 18 times per input after warm-up. Backend optimization and linking are excluded. Both the original and the additional implementation are emitted when specialization succeeds.

| Input | F1, ms | F2, ms | Time vs F1 [95%] | F1 RSS, MiB | F2 RSS, MiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| http | 51.71 | 53.77 | +4.04% [+3.65, +4.50] | 26.38 | 26.68 |
| application | 79.47 | 79.36 | -0.04% [-0.21, +0.20] | 31.30 | 31.31 |
| primary | 31.61 | 31.71 | +0.04% [-0.14, +0.68] | 20.31 | 20.30 |
| equivalent | 32.60 | 32.59 | +0.04% [-0.17, +0.60] | 20.55 | 20.48 |

The HTTP and codec object shrank from 27,080 to 26,208 bytes. Despite the additional exports, the Mach-O instruction section (`__TEXT,__text`) shrank from 14,456 to 13,280 bytes (-8.14%). This comparison uses the [same checked IR as the compiler timings](verification.json) at a common source path and `clang -O3`. It includes both handlers and their helpers. The Rust host and binary checksum are excluded. The complete test executable also contains Rust adapter code, test functions and alignment padding. Its size does not isolate handler code.

## Verification and decision

The [release check](verification.json) compared 68 sources against their archived diagnostics and IR, including four expected rejections. The default matched its own baseline. F1 and F2 matched A3 on these programs. The bootstrap build reported that its existing rounded P8, P10 and P11 transformations were skipped pending review of the changed compiler IR. Default selection was unchanged.

The release CLI passed all 226 command tests, six compiler-mode tests and one binary unit test. The native validation probe also passed. Eight framed runtime tests include invalid committed ranges and a blocked send while another stream changes the offset. The service library passed three unit tests and Clippy. The F2 adapter passed 13 tests with records enabled. The two socket entry points require inherited descriptors and ran under the benchmark harness. Five Python harness tests also passed.

Keep F2 opt-in. The gain on HTTP does not establish a general gain for input-only kernels. Before enabling automatic selection in other hosts, measure the cost of the extra entry point and private fallback under backpressure, cancellation, real TCP, database waits and a second target. The [archive checker](verify.py) recomputes the timing summaries from the archived JSON and CSV samples.
