# F3. When direct buffer access pays off

27 December 2026 · [Compiler contract](../../../../docs/semantic-planning.md#f3-pricing-direct-access) · [Service procedure](../../../todo/README.md#pricing-direct-access) · [CPU procedure](../../../universality/README.md#pricing-direct-access) · [Archive checker](verify.py)

**On the original binary mix, the 48-round repeat measured 1,070,304 records/s.** Paired F3 throughput changed by +1.54% [+1.01, +2.06] against direct F2 and +0.15% [-0.46, +0.46] against copying F1. The server used 8.45 MiB peak RSS. The original shorter series and the comparison against frozen controls are retained below.

**HTTP kept the F2 path.** At 1,024 concurrent streams F3 processed 991,187 verified CRUD requests/s at 1.097 ms p99. The current F2 and F3 HTTP executables have the same SHA-256. Both CPU suites have identical F2 and F3 object bytes. Timing differences between identical executables cannot establish a compiler gain.

The study uses Darwin ARM64. The main transport is preconnected Unix socket pairs. The local TCP check is separate. Each service runs with one owner, in-memory state and no TLS or database. The Clust test adapter explicitly supplies the host contract. The selector stays opt-in.

Tables give medians after warm-up. Percentage changes use medians of ratios within the same round. The bracketed bounds are paired 95% bootstrap intervals over 5,000 resamples. A positive throughput change favors the candidate. A negative latency change favors the candidate. The ratios can differ from ratios of column medians. These intervals are descriptive for this machine and do not adjust for multiple comparisons.

## What slowed down

The [earlier F2 run](../buffers/README.md#binary-records) lost 1.55% on a stream of seven lengths from 0 to 511 bytes. Each request carried four additional delimiter bytes and produced an eight-byte weighted checksum. The following experiments held the work and validated values constant.

1. With transport removed, the Rust framing loop and both Clust entries in one executable took 100.01 ns per record with a copy and 79.79 ns direct. That is a 20.2% reduction in time. The [raw replay](probe.json) has 24 pairs of 114,688 calls.
2. With sockets, the same dispatch loop and the same Clust object lost 1.23% when switched to direct access. Server user CPU fell by 6.40 ms and system CPU increased by 6.16 ms per run. Forcing the Rust handler into or out of the caller did not restore a consistent gain. A code layout change between separately linked binaries cannot account for the within-binary result.
3. With a turn counter, the original mix required about 28% more owner turns under direct access. Each [turn](../../../../runtime/src/io/readiness/framed.rs) polls readiness and handles up to 64 streams. Sending the same seven frames together instead of waiting for each reply brought the two turn counts close and reversed the throughput difference. The client verified all seven results in both cases.

The evidence points to how quickly the two processes produce work for each other and how much work is available per readiness poll. It does not isolate a particular system call. At 16 bytes the direct case lost throughput despite fewer turns. The measurements do not support using turn count alone to predict the result.

### Dispatch with the original client

Each of the eight cases ran in each launch position three times, with 229,376 requests per sample. The frozen executables are the historical F1 and F2 servers. The six remaining rows use one [diagnostic executable](../../../todo/async_pg/src/native/record_probe.rs). The switch pair also shares one handler body. CPU times include startup, warm-up and shutdown.

| Dispatch | Copy, req/s | Direct, req/s | Copy user / system, ms | Direct user / system, ms | Direct gain [95%] |
| --- | ---: | ---: | ---: | ---: | ---: |
| Frozen | 1,112,616 | 1,097,016 | 62.15 / 160.00 | 56.48 / 165.55 | -1.17% [-2.98, +2.66] |
| Inline | 1,121,478 | 1,094,960 | 62.19 / 158.09 | 56.74 / 166.23 | -2.27% [-4.59, +0.20] |
| Call | 1,115,530 | 1,091,620 | 63.28 / 158.74 | 56.88 / 166.42 | -1.77% [-3.97, +0.81] |
| Switch | 1,107,856 | 1,093,187 | 63.31 / 160.03 | 56.91 / 166.19 | -1.23% [-1.94, -0.03] |

### Calibration with a single dispatch path

The [pressure experiment](pressure.json) has 12 pairs per condition. Counts exclude the final turn that closes the owner. Client CPU includes all client threads. The batched client sends the same 782 bytes in one write and verifies all 56 response bytes. No change to scheduling policy or the application algorithm was required.

| Mix | Access | Records/s | User, ms | System, ms | Client CPU, ms | Owner turns | Direct gain [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| mixed | copy | 1,110,236 | 63.68 | 159.74 | 233.09 | 16,718 | Reference |
| mixed | direct | 1,085,084 | 57.24 | 167.34 | 237.97 | 21,463 | -2.34% [-2.57, -1.21] |
| batch | copy | 1,580,537 | 58.11 | 100.62 | 165.56 | 4,620 | Reference |
| batch | direct | 1,674,630 | 50.91 | 99.79 | 158.13 | 4,647 | +5.30% [+4.40, +7.20] |

The isolated cutoff uses the smallest tested length with a positive lower bound that persists at every larger tested length. This gives 384 bytes. Sizes 192 and 256 are uncertain. The cutoff is a conservative estimate on these samples. It is not a measured discontinuity. See [all pressure cases](pressure.csv) for the low-concurrency and TCP controls.

| Payload, bytes | Copy, req/s | Direct, req/s | Direct gain [95%] |
| --- | ---: | ---: | ---: |
| 16 | 1,080,752 | 1,056,104 | -2.74% [-3.19, -1.65] |
| 64 | 1,102,102 | 1,078,649 | -2.06% [-3.02, -1.04] |
| 128 | 1,138,547 | 1,106,738 | -2.75% [-6.14, -1.41] |
| 192 | 1,124,140 | 1,126,131 | -0.65% [-2.26, +0.86] |
| 256 | 1,053,430 | 1,052,602 | +1.98% [-2.32, +4.12] |
| 384 | 943,532 | 990,180 | +4.47% [+4.07, +4.84] |
| 512 | 847,554 | 892,983 | +5.78% [+4.12, +7.46] |
| 640 | 771,963 | 814,013 | +5.39% [+4.87, +6.02] |
| 768 | 708,286 | 742,793 | +4.25% [+3.20, +5.24] |
| 960 | 614,786 | 649,836 | +5.09% [+4.54, +6.37] |

### What ARCO does with these measurements

SEAL requires the full F2 contract first. ARCO prices the resulting transfer using the number of terminal outputs. Input-only transfers use a 384-byte minimum for isolated frames and zero when a suffix is already buffered. For one or two terminal destinations it retains direct access at any length. There is no timer, socket counter or application-specific function name in the selection logic. The direct entry gets only the current frame. The fallback keeps the ordinary export for short input, missing proofs, unpriced targets and checked failures.

The [emitted offers and bound values](paired.json) include two zero minimums for the HTTP handler and the codec. Both binary entries use the same Clust object as F2. Only the host's decision differs. The mixed stop-and-wait workload sends one 511-byte record and six smaller ones per cycle. The large record uses direct access, the other six use the ordinary entry.

## Uninstrumented dispatch on the binary workload

These servers use their normal dispatch paths without diagnostic counters. Each main sample verifies 229,376 records at 1,024 simultaneous streams. The historical comparison has 20 rotating rounds and reuses the original binaries. Manual R12 and the queued server are separate controls.

| Server | Records/s | p99, ms | Server CPU, ms | RSS, MiB | F3 gain [95%] |
| --- | ---: | ---: | ---: | ---: | ---: |
| F3 | 1,114,514 | 0.958 | 222.63 | 8.44 | Reference |
| F2 | 1,102,146 | 0.976 | 222.39 | 8.39 | +1.21% [+0.44, +1.63] |
| F1 | 1,112,689 | 0.959 | 222.68 | 8.51 | +0.16% [-0.26, +0.49] |
| Manual R12 | 1,091,502 | 0.993 | 223.11 | 8.42 | +2.17% [+0.53, +2.58] |
| Queued | 796,339 | 1.575 | 310.11 | 9.51 | +40.10% [+39.17, +40.40] |

The first matched run rebuilt all three stages on one compiler, runtime and adapter. The throughput interval against F2 included zero. A separate 48-round repeat was then specified using the same client, binaries and fixed prices. Both runs are shown separately. No samples were dropped or pooled.

| Series | F1, req/s | F2, req/s | F3, req/s | F3 vs F2 [95%] | F3 vs F1 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: |
| Matched, 18 rounds | 1,113,321 | 1,099,468 | 1,106,072 | +1.00% [-0.23, +1.91] | -0.16% [-0.64, +0.39] |
| Repeat, 48 rounds | 1,072,057 | 1,057,276 | 1,070,304 | +1.54% [+1.01, +2.06] | +0.15% [-0.46, +0.46] |

### Other inputs and load changes

These [12-round checks](validation.csv) use the same bound prices and servers. Fixed lengths of 96, 320, 383 and 800 were held out of calibration. The 384-byte case retests the cutoff. The ramp keeps 1,024 streams open and moves the active subset from 16 to 256 to 1,024 to 64. Local TCP uses 64 streams. Except for the final TCP CRUD row the figures count binary records. Batching uses group completion for all seven responses, so only throughput is compared.

| Case | F1, req/s | F2, req/s | F3, req/s | F3 vs F2 [95%] | F3 vs F1 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: |
| 96 B | 1,048,048 | 1,034,426 | 1,041,926 | +1.35% [+0.35, +2.19] | -0.10% [-1.86, +0.96] |
| 320 B | 991,174 | 995,058 | 979,250 | -1.68% [-4.20, +0.49] | -0.26% [-1.97, -0.02] |
| 383 B | 930,787 | 973,623 | 938,724 | -4.24% [-7.21, -3.29] | +0.04% [-1.50, +1.68] |
| 384 B | 928,572 | 966,768 | 964,926 | -0.39% [-0.95, +0.42] | +3.37% [+2.00, +4.25] |
| 800 B | 676,262 | 705,551 | 703,230 | +0.03% [-0.76, +0.60] | +4.51% [+4.14, +5.98] |
| Mixed | 1,053,380 | 1,058,683 | 1,065,178 | +1.44% [-0.71, +2.33] | +0.49% [-0.87, +2.19] |
| Batch of seven | 1,604,930 | 1,690,554 | 1,689,102 | -0.06% [-1.55, +0.59] | +5.43% [+3.66, +5.85] |
| Changing load | 1,037,202 | 1,032,768 | 1,032,595 | +1.00% [-0.10, +1.46] | +0.34% [-0.73, +0.75] |
| TCP binary | 320,964 | 320,106 | 322,408 | -0.17% [-5.76, +6.77] | +0.14% [-6.45, +12.01] |
| TCP CRUD | 306,491 | 305,218 | 305,558 | +0.33% [-0.96, +0.70] | -0.54% [-1.40, +0.16] |

The conservative cutoff misses a profitable case. At 383 bytes F3 still copies and loses 4.24% against F2. At 384 bytes the direct path gains 3.37% over F1. The 320-byte comparison with F2 remains inconclusive. The short 96-byte case gains 1.35% over F2. At 800 bytes and for grouped frames F3 retains the F2 benefit against F1. The load ramp and TCP checks do not establish an additional gain over F2. The cutoff was left fixed for all validation rounds. A new calibration should sample the gap between 256 and 384 bytes on an independent trace.

### Backpressure and peer cancellation

The [blocked-send run](blocked.json) uses the same uninstrumented server builds, 256 active streams and eight additional sockets with full send queues. Four peers closed during the active run. The other four waited until the active clients finished and checked the exact delayed response, including checksums on both sides of the cutoff and missing HTTP rows at sparse keys. Each case has 12 rotating rounds of 114,688 timed requests. Throughput counts only active clients. These figures measure progress with blocked peers. They cannot establish the isolated cost of cancellation.

| Case | F1, req/s | F2, req/s | F3, req/s | F3 p99, ms | F3 vs F2 [95%] | F3 vs F1 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mixed binary | 1,107,026 | 1,087,964 | 1,105,284 | 0.265 | +1.19% [+0.84, +2.32] | -0.11% [-0.55, +0.21] |
| HTTP CRUD | 908,032 | 985,796 | 984,146 | 0.296 | +0.12% [-0.36, +0.47] | +8.57% [+7.85, +9.26] |

## Concurrent Todo Backend

All nine HTTP cases ran for 18 rotating rounds per load. Each implementation occupied each launch position twice. The original A3 and PURO binaries match byte for byte and share one timing slot. The standalone handwritten ARM64 server handles a narrower grammar. The Hyper + ARM64 control replaces the codec within Rust Hyper. Manual R12 uses handwritten specialization of the service path. The current selectors have no such template enabled. Peak RSS and CPU are for the server process.

### CRUD

Each sample covers 917,504 requests including insert, read, two updates, reread, delete and a missing read.

| Server | Requests/s | p50, ms | p99, ms | CPU, ms | RSS, MiB | F3 gain [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| F3 | 991,187 | 1.029 | 1.097 | 943 | 13.80 | Reference |
| F2 | 993,656 | 1.029 | 1.090 | 942 | 13.83 | +0.16% [-0.60, +1.49] |
| F1 | 904,272 | 1.117 | 1.323 | 1,034 | 14.05 | +9.60% [+8.77, +10.57] |
| Manual R12 | 968,335 | 1.052 | 1.157 | 967 | 13.81 | +2.33% [+1.06, +3.44] |
| A3 / previous PURO | 617,467 | 1.670 | 1.905 | 1,509 | 15.20 | +60.60% [+57.56, +62.62] |
| COLI-only | 414,114 | 2.477 | 2.783 | 2,244 | 15.19 | +139.04% [+136.24, +142.88] |
| Rust Hyper | 439,514 | 2.329 | 2.610 | 2,116 | 28.52 | +125.95% [+124.19, +129.00] |
| Standalone ARM64 | 882,150 | 1.158 | 1.215 | 930 | 7.83 | +12.59% [+11.83, +13.71] |
| Hyper + ARM64 codec | 453,748 | 2.251 | 2.497 | 2,050 | 28.50 | +117.90% [+115.79, +120.25] |

### GET

Each sample covers 229,376 reads of pre-seeded rows.

| Server | Requests/s | p50, ms | p99, ms | CPU, ms | RSS, MiB | F3 gain [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| F3 | 989,506 | 1.032 | 1.066 | 248 | 13.73 | Reference |
| F2 | 991,496 | 1.029 | 1.066 | 247 | 13.75 | -0.13% [-0.79, +0.54] |
| F1 | 977,574 | 1.045 | 1.075 | 252 | 13.97 | +1.21% [+0.84, +1.78] |
| Manual R12 | 975,522 | 1.047 | 1.075 | 252 | 13.77 | +1.83% [+1.07, +2.26] |
| A3 / previous PURO | 625,630 | 1.626 | 1.705 | 388 | 15.14 | +59.01% [+55.80, +59.39] |
| COLI-only | 421,920 | 2.410 | 2.488 | 566 | 15.05 | +134.74% [+134.23, +135.58] |
| Rust Hyper | 480,368 | 2.123 | 2.240 | 503 | 28.48 | +106.76% [+105.60, +107.97] |
| Standalone ARM64 | 876,579 | 1.167 | 1.208 | 241 | 7.83 | +13.30% [+12.88, +14.23] |
| Hyper + ARM64 codec | 488,718 | 2.088 | 2.207 | 494 | 28.45 | +103.00% [+102.45, +103.68] |

### One compiler and one runtime

The [matched repeat](paired.csv) has 18 rounds with six launches per position. F3 and current F2 are identical for HTTP. Their differences estimate measurement variation. The binary builds differ in dispatch and share the generated Clust handler object.

| Case | Base | Base req/s | F3 req/s | F3 gain [95%] | Base p99, ms | F3 p99, ms | p99 change [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| CRUD | F2 | 996,463 | 994,349 | -0.06% [-0.73, +0.47] | 1.071 | 1.075 | +0.11% [-0.71, +0.71] |
| CRUD | F1 | 905,896 | 994,349 | +10.02% [+9.14, +10.56] | 1.314 | 1.075 | -17.80% [-18.60, -15.96] |
| GET | F2 | 988,050 | 987,582 | +0.20% [-0.95, +0.62] | 1.069 | 1.074 | +0.65% [-1.04, +2.00] |
| GET | F1 | 975,401 | 987,582 | +1.17% [+0.49, +2.29] | 1.074 | 1.074 | -0.36% [-1.60, +0.77] |
| Records | F2 | 1,099,468 | 1,106,072 | +1.00% [-0.23, +1.91] | 0.975 | 0.958 | -1.32% [-3.06, -0.16] |
| Records | F1 | 1,113,321 | 1,106,072 | -0.16% [-0.64, +0.39] | 0.961 | 0.958 | -0.30% [-1.71, +2.16] |

### Short CRUD sweep

Each sample covers 7,168 verified requests. These short runs include startup effects. The [full table](http.csv) includes all controls, latencies, CPU time and peak memory.

| Streams | F1 | F2 | F3 | A3 / PURO | COLI | Hyper | ARM64 | R12 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 129,288 | 133,046 | 132,604 | 110,821 | 108,336 | 138,366 | 154,946 | 131,702 |
| 16 | 790,741 | 840,265 | 843,820 | 541,872 | 384,939 | 404,630 | 773,634 | 810,050 |
| 64 | 853,246 | 933,921 | 930,255 | 598,768 | 415,013 | 458,990 | 888,719 | 868,715 |
| 256 | 910,020 | 977,894 | 973,288 | 621,036 | 407,565 | 457,764 | 878,189 | 957,050 |
| 1024 | 902,132 | 941,143 | 940,631 | 570,031 | 367,420 | 449,904 | 849,502 | 938,737 |

## Five CPU workloads

Both forms passed 1,040 oracle checks per module. The 6,050 observations cover five main inputs, five variations and eleven implementations across both source forms. Each main input has 33 rounds per implementation, each variation has 22. Times below are median microseconds per invocation. Lower is better. The compiler row measures a graph traversal kernel. These kernels exclude network and storage I/O.

### Primary source

| Workload | F3 | F2 | F1 | A3 | PURO | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.0628 | 1.0674 | 1.0636 | 1.0645 | 1.3189 | 0.9853 | 0.8815 | 0.8851 |
| ClustMQ | 0.5310 | 0.5209 | 0.5221 | 0.5237 | 0.5811 | 1.6647 | 0.5597 | 0.4393 |
| ClustLog | 177.4883 | 179.0404 | 177.7864 | 179.2773 | 558.5716 | 176.5065 | 167.5312 | 149.8464 |
| ClustWorld | 5.1908 | 5.2609 | 5.2288 | 5.2044 | 164.2140 | 145.6071 | 128.7437 | 129.7295 |
| Compiler graph | 16.3735 | 16.1272 | 16.4460 | 16.2147 | 15.8929 | 12.2560 | 9.9545 | 8.7364 |

### Equivalent source

| Workload | F3 | F2 | F1 | A3 | PURO | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.0595 | 1.0604 | 1.0594 | 1.0604 | 1.3119 | 0.9836 | 0.8715 | 0.8904 |
| ClustMQ | 0.5161 | 0.5275 | 0.5280 | 0.5264 | 1.7205 | 1.6635 | 0.5593 | 0.4356 |
| ClustLog | 178.3385 | 177.3998 | 177.2279 | 177.3945 | 553.5026 | 175.1354 | 168.6484 | 153.8438 |
| ClustWorld | 5.2171 | 5.2726 | 5.2825 | 5.2088 | 162.9769 | 145.7463 | 128.8367 | 129.7474 |
| Compiler graph | 16.5219 | 16.1730 | 16.5098 | 16.4291 | 16.2686 | 12.2933 | 10.1339 | 8.6548 |

Neither module has a host buffer contract. Both emitted IR and object code match F2 byte for byte. See the [primary](f3.csv) and [equivalent](alt-f3.csv) CSV files for all variations, S6, U3, V3, intervals and process RSS.

## Standalone Todo and compiler cost

The [sequential replay](replay.csv) measures the complete application through the transport shim. It validates the first output against the application model and checks output hashes on each subsequent run. CRUD has 32 rounds and the steady trace has 16. The Clust application has no host binding for F3. Its checked LLVM IR is unchanged.

| Case | F3 req/s | F2 req/s | F1 req/s | PURO req/s | COLI req/s | Hyper req/s | ARM64 req/s | F3 vs F2 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| crud | 1,923,874 | 2,004,720 | 2,049,100 | 1,993,795 | 1,620,166 | 47,952 | 1,690,572 | -3.82% [-4.72, -1.77] |
| steady | 4,021,694 | 4,025,492 | 4,032,675 | 4,023,090 | 2,807,867 | 53,494 | 3,292,644 | -0.29% [-1.07, +1.18] |

The short CRUD run lost 3.82% against F2, while the steady interval includes zero. A [128-pair repeat](order.csv) with only F2 and F3 and equal time in both launch positions reduced the short difference to −1.03% [−1.55, −0.28]. The linked files have different hashes, but the measured LLVM IR and Mach-O instruction sections have identical hashes. The short run includes launching a new process and writing all responses. This residual difference remains unexplained. No buffer offer applies to the standalone application.

The [compiler study](cost.csv) measured wall time through checked LLVM emission and peak process RSS for the same release compiler. Each of six modes ran 18 times per input after warm-up. Backend optimization and linking are excluded. F3 changes only offer comments in the HTTP module. The other three inputs have identical F2 and F3 IR.

| Input | F1, ms | F2, ms | F3, ms | Time vs F2 [95%] | F2 RSS, MiB | F3 RSS, MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| http | 52.70 | 54.94 | 54.97 | +0.25% [-0.32, +0.56] | 26.44 | 26.56 |
| application | 81.48 | 81.48 | 80.97 | -0.20% [-0.84, -0.08] | 30.98 | 30.97 |
| primary | 32.57 | 32.48 | 32.56 | +0.18% [-0.39, +0.84] | 20.15 | 20.16 |
| equivalent | 33.36 | 33.55 | 33.37 | -0.17% [-0.81, +0.33] | 20.39 | 20.25 |

## Verification and limits

The uninstrumented socket runs verified 374,528,288 replies across [main](http.json), [matched](paired.json), [validation](validation.json) and [blocked-send](blocked.json) measurements. The [release check](verification.json) compared 68 programs against archived diagnostics and IR including four expected rejections. The default matched its own baseline. F2 and F3 matched A3 on these programs. The bootstrap build reported that its existing rounded P8, P10 and P11 transformations were skipped pending review of the changed compiler IR.

The [sanitizer driver](../../../todo/buffer_probe.c) exercises both entries including short destinations, guarded outputs, input lengths 0 through 1,024 and a separate packet relay. The [allocation and callback counts](bytes.csv) matched F2. These counts describe the two execution paths in isolation. F3 deliberately retains the copy for short isolated input. Functional checks cover sparse and dense key sets, split and pipelined input, short writes, blocked sends, cancellation, range validation and recovery before publication.

Keep F3 opt-in. The calibration applies to this framed owner and this target family. A suffix may contain only part of the next message. One- and two-destination handlers keep the F2 policy. A second target, broader payload distributions and real database waits remain open before changing default PURO or R345c.
