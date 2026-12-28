# Automatic service selection with LIRA, SEAL and ARCO

27 December 2026 · [Design](../../../../docs/semantic-planning.md#automatic-service-plans) · [Checkpoints](../../../../docs/native-compiler-checkpoints.md#automatic-service-plans) · [Service runs](../../../todo/README.md#automatic-service-selection) · [CPU runs](../../../universality/README.md#automatic-service-selection)

**F1 reached 896,347 checked HTTP requests/s at 1,024 concurrent streams.** Across matched rounds this was 45.52% above A3, 3.94% above the standalone ARM64 server and 6.08% below manual R12. ARM64 still had lower median p99, CPU time and RSS. On sustained reads the F1 and manual R12 throughput interval includes a tie.

These are opt-in results for an in-memory service on preconnected Unix socket pairs. No TCP, TLS or PostgreSQL timings are implied. The host can bind a compiler offer because it knows which callbacks complete synchronously, which streams are independent and what the store exposes. Only the test adapter consumes those offers today. The default compiler and R345c runtime remain unchanged.

## What changed

- **F0** recognizes a synchronous byte operation, verifies the direct call closure and publishes its required callbacks. An eligible owner uses typed frame state, indexed readiness, prepared sends and up to two extra immediate transitions. A queued suffix or a wait ends the fused work. These are capabilities of the existing R8, R9 and R11 implementations.
- **F1** adds stable integer parameter ordinals. Under a private point-access contract the host selects [adaptive pages](../../../../runtime/service/src/lib.rs) and encodes a borrowed result before the next mutation. Occupied pages replace hash lookups for dense keys, and sparse or large keys remain hashed. This comparison combines storage and reply lifetime changes.
- **Manual R12** uses the earlier `control,r7,r8,r9,r11,r12` experiment, including its separate direct buffer path and fixed index. Neither compiler candidate sets a manual trial. Both use the same HTTP and codec sources as the earlier A3 run. This comparison cannot assign the remaining gap to any one change.

The [binding contract](../../../../compiler/service_plan.rs) and compiler contain no service-specific symbol list, workload test or route matching. The [adapter](../../../todo/async_pg/build.rs) names its own functions and declares facts about the foreign host. A stable scalar argument does not prove that a foreign map exists. The emitted handler instructions stay identical to A3 at a common source path after removing the service comments. The speedup comes from the owner's choice of implementation.

## Sustained HTTP at 1,024 streams

Each entry is a median across 14 measured rounds following a warm-up. CPU covers the server process, and RSS is its peak resident memory. The last column is the median of within-round throughput changes for the candidate relative to that row, with a paired 95% bootstrap interval. Rounding and pairing can make it differ from the ratio of the two medians. Each stage has its own contemporary controls. A3 and the previous PURO server were byte-identical in the [original experiment](../todo/README.md), so they share a timing slot.

### CRUD

Each sample covers 917,504 requests. One cycle creates, reads, changes completion and title, reads the updated row, deletes and checks a missing read. The client verifies responses before accepting a sample.

| Stage and server | Requests/s | p50, ms | p99, ms | CPU, ms | RSS, MiB | Candidate vs row [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| F0 · Clust candidate | 853,704 | 1.189 | 1.485 | 1,094.6 | 14.28 | Reference |
| F0 · A3 / previous PURO | 626,184 | 1.645 | 1.896 | 1,490.3 | 15.19 | +36.21% [+34.11, +38.58] |
| F0 · COLI-only | 418,408 | 2.453 | 2.771 | 2,220.2 | 15.22 | +104.72% [+98.80, +106.70] |
| F0 · Rust Hyper | 445,537 | 2.294 | 2.570 | 2,087.2 | 28.55 | +90.62% [+88.72, +96.19] |
| F0 · Standalone ARM64 | 878,474 | 1.159 | 1.271 | 931.3 | 7.83 | -3.03% [-4.82, -1.02] |
| F0 · Hyper + ARM64 codec | 455,205 | 2.239 | 2.575 | 2,041.8 | 28.48 | +88.38% [+84.20, +91.48] |
| F0 · Manual R12 | 962,462 | 1.052 | 1.247 | 971.8 | 13.80 | -11.00% [-11.67, -10.52] |
| F1 · Clust candidate | 896,347 | 1.122 | 1.411 | 1,043.3 | 14.05 | Reference |
| F1 · A3 / previous PURO | 615,104 | 1.672 | 1.953 | 1,516.1 | 15.19 | +45.52% [+43.06, +47.53] |
| F1 · COLI-only | 413,042 | 2.481 | 2.876 | 2,250.0 | 15.24 | +117.55% [+116.15, +119.88] |
| F1 · Rust Hyper | 430,198 | 2.361 | 2.796 | 2,156.8 | 28.53 | +109.10% [+107.08, +111.42] |
| F1 · Standalone ARM64 | 863,184 | 1.174 | 1.358 | 942.1 | 7.83 | +3.94% [+3.06, +5.65] |
| F1 · Hyper + ARM64 codec | 444,238 | 2.288 | 2.680 | 2,094.1 | 28.49 | +101.48% [+100.25, +102.95] |
| F1 · Manual R12 | 959,135 | 1.055 | 1.267 | 976.1 | 13.78 | -6.08% [-7.04, -5.13] |

### GET

Each sample covers 229,376 GET requests on pre-seeded rows. The client verifies deletion after timing.

| Stage and server | Requests/s | p50, ms | p99, ms | CPU, ms | RSS, MiB | Candidate vs row [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| F0 · Clust candidate | 926,776 | 1.100 | 1.130 | 264.6 | 14.23 | Reference |
| F0 · A3 / previous PURO | 645,439 | 1.580 | 1.687 | 377.1 | 15.14 | +44.51% [+42.47, +46.16] |
| F0 · COLI-only | 424,025 | 2.399 | 2.511 | 562.6 | 15.09 | +117.17% [+116.14, +118.40] |
| F0 · Rust Hyper | 484,940 | 2.101 | 2.280 | 497.2 | 28.51 | +90.31% [+88.56, +93.51] |
| F0 · Standalone ARM64 | 876,370 | 1.166 | 1.204 | 239.4 | 7.83 | +5.11% [+3.42, +5.52] |
| F0 · Hyper + ARM64 codec | 490,507 | 2.070 | 2.213 | 491.8 | 28.45 | +88.08% [+85.74, +89.21] |
| F0 · Manual R12 | 967,638 | 1.053 | 1.160 | 254.0 | 13.75 | -4.52% [-5.44, -4.07] |
| F1 · Clust candidate | 967,074 | 1.049 | 1.232 | 254.4 | 13.98 | Reference |
| F1 · A3 / previous PURO | 625,257 | 1.616 | 1.828 | 388.1 | 15.14 | +52.95% [+50.06, +55.39] |
| F1 · COLI-only | 419,647 | 2.416 | 2.602 | 569.5 | 15.09 | +130.17% [+128.16, +130.94] |
| F1 · Rust Hyper | 473,886 | 2.131 | 2.434 | 509.8 | 28.48 | +104.47% [+101.87, +107.19] |
| F1 · Standalone ARM64 | 868,171 | 1.171 | 1.327 | 242.2 | 7.83 | +11.39% [+11.07, +11.99] |
| F1 · Hyper + ARM64 codec | 478,494 | 2.108 | 2.408 | 504.7 | 28.45 | +101.63% [+99.20, +106.91] |
| F1 · Manual R12 | 960,637 | 1.058 | 1.222 | 256.0 | 13.75 | +0.54% [-0.20, +1.69] |

COLI-only uses the ordinary scheduler with PURO disabled. The comparison includes scheduling and handler changes. Rust Hyper uses Tokio and Serde on one thread. Hyper + ARM64 keeps Hyper and changes the codec. The [standalone ARM64 server](../../../todo/async_pg/server.s) has its own event loop and accepts the narrower trusted benchmark grammar. The clients exercise the common request subset.

### Incremental change from F0 to F1

[Sixteen additional pairs](paired.json) reused the exact two candidate executables and alternated their positions evenly. Both runs use 1,024 streams. This is the direct estimate of the incremental change from the point store and scoped reply.

| Test | F0 req/s | F1 req/s | Throughput [95%] | p99 [95%] | CPU [95%] | RSS [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| crud-long | 846,748 | 897,356 | +5.82% [+4.67, +6.76] | -8.02% [-10.88, -3.01] | -5.37% [-6.23, -4.41] | -1.86% [-2.18, -1.53] |
| get-long | 914,430 | 960,727 | +5.26% [+4.46, +6.22] | -5.03% [-7.51, -1.36] | -4.98% [-5.41, -3.85] | -1.81% [-1.98, -1.65] |

### Short CRUD sweep

Each sample contains 7,168 verified requests. These short runs expose ramp effects, especially at 1,024 streams. Both CSVs include every control and the corresponding latency and memory observations.

| Streams | F0 req/s | F0 vs A3 [95%] | F0 p99, ms | F1 req/s | F1 vs A3 [95%] | F1 p99, ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 130,056 | +16.80% [+15.36, +17.65] | 0.010 | 130,310 | +17.37% [+16.72, +18.30] | 0.011 |
| 16 | 745,794 | +33.95% [+31.95, +37.36] | 0.037 | 784,822 | +44.17% [+40.40, +45.11] | 0.033 |
| 64 | 828,875 | +34.96% [+33.85, +36.52] | 0.148 | 845,062 | +41.23% [+38.24, +41.92] | 0.131 |
| 256 | 867,642 | +38.17% [+35.69, +39.93] | 0.352 | 903,790 | +46.75% [+45.18, +48.50] | 0.329 |
| 1024 | 859,378 | +50.78% [+47.67, +52.80] | 1.404 | 892,152 | +58.47% [+57.09, +60.19] | 1.313 |

## Independent binary records

A delimited binary payload uses a [weighted checksum](../../../specializations/records.cl) and an eight-byte response. It has no route parser or row store. The callback set differs from HTTP and only the frame offer binds. Both stages ran 12 rounds with 229,376 checked records per sample across 1,024 streams. The historical control flag enables the queued binary protocol. The candidates append the copied record handler only. F1 has no point-store advantage on this workload.

| Stage and server | Records/s | p99, ms | RSS, MiB | Candidate vs row [95%] |
| --- | ---: | ---: | ---: | ---: |
| F0 · Candidate | 1,117,657 | 0.954 | 8.47 | Reference |
| F0 · Queued | 798,552 | 1.611 | 9.45 | +39.01% [+38.30, +40.84] |
| F0 · Manual R12 | 1,089,650 | 0.986 | 8.41 | +2.80% [+1.35, +3.95] |
| F1 · Candidate | 1,093,635 | 1.101 | 8.50 | Reference |
| F1 · Queued | 793,664 | 1.648 | 9.52 | +37.18% [+36.78, +38.14] |
| F1 · Manual R12 | 1,070,900 | 1.134 | 8.41 | +1.96% [+1.00, +3.14] |

## Five CPU workloads

Both forms of each source were built and checked against 1,040 oracle cases per module. F0 and F1 each ran 4,050 samples across the two forms. In each form nine executables rotated through all positions over 27 rounds per main workload and 18 per variation. Times below are median microseconds per call, lower is better. The paired A3 time divided by candidate time estimates relative throughput.

In all four builds the candidate and A3 objects were identical (13,024 bytes in the original form and 13,144 in the equivalent form). All five byte exports receive frame offers, but the CPU runner does not bind a stream. No new CPU speedup is attributable to F0 or F1. Earlier transformations, including the closed-form world update, still explain differences against PURO. The compiler workload measures the graph traversal kernel. Full compiler builds are outside this comparison.

### Original source

| Stage and workload | Candidate | A3 | PURO | Rust | C++ | ARM64 | Relative to A3 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| F0 · ClustKV | 0.9985 | 0.9929 | 1.2329 | 0.9318 | 0.8381 | 0.8594 | 0.996× [0.988, 1.002] |
| F0 · ClustMQ | 0.5122 | 0.5123 | 0.5656 | 1.6364 | 0.5498 | 0.4315 | 1.000× [0.999, 1.001] |
| F0 · ClustLog | 176.6250 | 176.6615 | 524.5873 | 173.5286 | 165.4857 | 145.1367 | 1.000× [0.999, 1.001] |
| F0 · ClustWorld | 5.1271 | 5.1265 | 156.3161 | 136.5112 | 120.4886 | 121.2481 | 1.000× [0.995, 1.003] |
| F0 · Compiler graph | 16.0190 | 15.6865 | 15.6255 | 11.4738 | 9.6384 | 8.5975 | 1.001× [0.985, 1.019] |
| F1 · ClustKV | 1.0530 | 1.0579 | 1.3029 | 0.9634 | 0.8483 | 0.8815 | 1.002× [0.994, 1.011] |
| F1 · ClustMQ | 0.5208 | 0.5212 | 0.5690 | 1.6578 | 0.5537 | 0.4353 | 0.999× [0.992, 1.006] |
| F1 · ClustLog | 177.9088 | 178.3008 | 539.4258 | 175.0234 | 166.8620 | 148.9010 | 0.999× [0.994, 1.004] |
| F1 · ClustWorld | 5.1797 | 5.2240 | 163.3468 | 143.0386 | 126.8097 | 129.1912 | 1.008× [0.999, 1.020] |
| F1 · Compiler graph | 16.3856 | 16.2012 | 16.0009 | 12.1007 | 9.8152 | 8.7699 | 0.998× [0.977, 1.009] |

### Equivalent source

| Stage and workload | Candidate | A3 | PURO | Rust | C++ | ARM64 | Relative to A3 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| F0 · ClustKV | 1.0103 | 1.0214 | 1.2498 | 0.9691 | 0.8386 | 0.8666 | 1.004× [0.995, 1.011] |
| F0 · ClustMQ | 0.5107 | 0.5106 | 1.6989 | 1.6391 | 0.5500 | 0.4306 | 1.000× [0.998, 1.000] |
| F0 · ClustLog | 176.2487 | 176.2318 | 530.1002 | 173.6263 | 165.4896 | 145.1758 | 1.000× [0.999, 1.001] |
| F0 · ClustWorld | 5.1302 | 5.1139 | 152.6099 | 136.2433 | 120.3530 | 125.5052 | 0.998× [0.996, 1.002] |
| F0 · Compiler graph | 15.7289 | 15.4335 | 15.6864 | 11.5931 | 9.8151 | 8.5841 | 0.989× [0.970, 1.025] |
| F1 · ClustKV | 1.0610 | 1.0566 | 1.3074 | 0.9787 | 0.8503 | 0.8748 | 0.998× [0.992, 1.004] |
| F1 · ClustMQ | 0.5226 | 0.5218 | 1.7747 | 1.6777 | 0.5729 | 0.4452 | 1.000× [0.991, 1.004] |
| F1 · ClustLog | 177.3685 | 179.6419 | 549.7122 | 179.2252 | 167.6693 | 150.5130 | 1.003× [0.995, 1.011] |
| F1 · ClustWorld | 5.1899 | 5.1810 | 162.7300 | 145.0422 | 128.3685 | 129.1774 | 1.001× [0.995, 1.010] |
| F1 · Compiler graph | 16.0568 | 16.0359 | 16.4854 | 12.2524 | 10.1404 | 8.7306 | 1.001× [0.995, 1.011] |

The full CSV files also include S6, U3, V3, input variants and RSS. Small isolated differences on the variants appear even with identical object bytes. These intervals describe each comparison separately and have no correction for multiple comparisons.

## Sequential Todo application

The [ordinary Clust application](../../../todo/clust/main.cl) owns parsing, routing and storage. It exchanges requests through the same C transport as the earlier sequential study. It has no matching external frame owner. Both selectors emitted byte-identical LLVM to A3, including the checked failure paths. The executable controls were frozen from the earlier study and the input and output hashes matched. Timings include process startup and stream I/O. They cannot be combined with the concurrent HTTP series.

| Stage and input | Rounds | Requests | Candidate/s | A3/s | PURO/s | COLI/s | Hyper/s | ARM64/s | Change vs A3 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| F0 · crud | 24 | 10,496 | 2,133,428 | 2,164,714 | 2,174,751 | 1,747,877 | 48,825 | 1,791,749 | -1.96% [-5.04, +0.62] |
| F1 · crud | 24 | 10,496 | 2,083,865 | 2,165,266 | 2,183,461 | 1,772,943 | 48,840 | 1,799,001 | -2.99% [-5.92, -1.90] |
| F0 · steady | 12 | 98,832 | 4,061,922 | 4,089,157 | 4,082,589 | 2,853,633 | 53,573 | 3,338,329 | -1.17% [-1.78, +0.49] |
| F1 · steady | 12 | 98,832 | 4,092,779 | 4,071,216 | 4,100,352 | 2,861,449 | 53,495 | 3,348,835 | +0.53% [-1.55, +1.85] |

A different time with identical application IR does not establish a compiler improvement. The sequential test is the negative control for the owner boundary.

The first short batch measured F1 at −2.99% relative to A3. A [72-round repeat](repeat.json) using the same linked Clust executables gave −0.61% [−1.37, −0.01] for F1 and −0.09% [−1.06, +0.80] for F0. All three executable code sections had the same `otool` dump hash. The measured difference includes process startup, linking metadata and system noise. We have no evidence of a change to the instructions in the batch application. The Rust executable uses Tokio standard I/O and the handwritten batch executable accepts a narrower grammar.

## Compiler cost

[Emission timings](cost.csv) cover startup, analysis and writing LLVM IR, excluding Clang and linking. There were 18 rotating rounds per module and selector after one warm-up. All 432 timed output hashes were checked. Each current-compiler mode uses the same release CLI. The [raw data](cost.json) also include frozen PURO, current default and COLI-only. The build retained the bootstrap review gate, which skipped rounded P8, P10 and P11 after the compiler IR changed.

None of the F0 or F1 intervals for elapsed time exclude a tie with A3. This comparison measures the selector within one compiler. For the HTTP module the earlier frozen PURO executable used 22.55 MiB versus about 26.34 MiB for current A3 and F1. The frozen comparison includes other compiler and bootstrap changes.

| Input | A3, ms | F0, ms | F1, ms | RSS in order, MiB | F0 vs A3 [95%] | F1 vs A3 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| HTTP and codec | 51.801 | 51.803 | 51.761 | 26.34 / 26.36 / 26.34 | -0.05% [-0.45, +0.58] | +0.19% [-0.42, +0.60] |
| Sequential application | 80.018 | 80.078 | 80.181 | 31.34 / 31.39 / 31.33 | +0.30% [-0.24, +0.74] | +0.32% [-0.06, +0.75] |
| Five kernels | 31.706 | 31.813 | 31.850 | 20.32 / 20.33 / 20.32 | +0.50% [-0.44, +1.17] | +0.08% [-0.51, +0.52] |
| Equivalent form | 32.842 | 32.743 | 32.782 | 20.43 / 20.43 / 20.45 | -0.01% [-0.70, +0.83] | -0.12% [-0.35, +0.76] |

## Reproduction and checks

- The [original control hashes](../todo/http.json) and [manual R12 hashes](../todo/r12.json) are checked before timing. The concurrent runs used macOS 26.6.2 ARM64, one service owner and a separate verifying load process. Each stage contains 722 timed samples and 124,164,096 checked responses including binary records. A separate 16-pair repeat contributes 64 more samples. Warm-ups are excluded.
- Staged development drivers emitted release LLVM with overflow checks enabled. Their own build times are excluded. [Release verification](verification.json) checks the original paths for both application forms and both services at each stage, along with default and A3 parity, diagnostics and the four rejected inputs in a 68-program inventory. The F0 snapshot predates the F1 host dependency and point binding. Its source hashes reflect that version. The final CLI can reproduce its emitted module. LLVM embeds source paths in panic strings, so comparisons against A3 use identical paths.
- Tests cover a renamed telemetry export, nested callbacks, invalid types, missing owner promises, duplicate offers, changed scalar keys and disabled modes. The generic table tests compare 100,000 operations with a hash map, verify moves and drops for a non-cloneable element and cover sparse, negative, oversized and out-of-range keys. The service tests check partial framing, pipeline order, invalid suffixes, response bytes, send completion and the independent record calculation.
- The [archive checker](verify.py) reconstructs the CSV files and direct intervals from the raw samples. See the [service reproduction instructions](../../../todo/README.md#automatic-service-selection) for the frozen inputs and commands. The [next checkpoints](../../../../docs/native-compiler-checkpoints.md#automatic-service-plans) cover direct buffers and limits under other environments.

| Evidence | F0 | F1 |
| --- | ---: | ---: |
| Concurrent HTTP and records | [CSV](f0-http.csv) · [JSON](f0-http.json) | [CSV](f1-http.csv) · [JSON](f1-http.json) |
| Sequential application | [CSV](f0-replay.csv) · [JSON](f0-replay.json) | [CSV](f1-replay.csv) · [JSON](f1-replay.json) |
| Primary kernels | [CSV](f0.csv) · [JSON](f0.json) | [CSV](f1.csv) · [JSON](f1.json) |
| Equivalent kernels | [CSV](alt-f0.csv) · [JSON](alt-f0.json) | [CSV](alt-f1.csv) · [JSON](alt-f1.json) |
