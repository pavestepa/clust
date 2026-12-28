# A8.1 · Independent computation fragments

28 December 2026 · [Plan](../../../../docs/native-compiler-checkpoints.md#a8--independent-computation-fragments) · [Contract](../../../../docs/semantic-planning.md#a8-independent-computation-fragments) · [A7](../review/README.md) · [Reproduction](../../../universality/README.md#a81-independent-fragments) · [Verifier](verify.py)

**Keep A8.1 opt-in.** Adding a checked `+ 1` after the loop blocked two A7 schedules. A8 recovers them by proving which loop results the next block may observe. The edited ClustWorld kernel runs at 31.16× A7 throughput and ClustLog at 3.03×. Both original source forms produce byte-identical A7 and A8 CPU objects. Todo also has identical A7 and A8 HTTP and record executables. There is no new speedup to attribute to A8 on those unchanged programs.

All comparisons use one Darwin ARM64 host. The application and build rotations vary implementation order and discard a warm-up round. The full compiler runs separately for three measured rounds. Tables report medians. A8 / A7 is the median of the per-round throughput ratios, computed from equal work. A value above 1 favors A8. Ratios can differ from a ratio of the two time medians. Brackets give paired 95% bootstrap intervals with 5,000 resamples. These intervals describe variation within this run. They cannot rule out effects from a fixed executable layout.

## Edited programs

The [source edit](../../../universality/review_builds.py) adds one to the final result of every implementation. Each of the eight drivers returned 1,040 expected answers before timing. An independent model checked the original answers before the edit. Each driver links five separate native objects into the same Rust harness. This is a separate comparison from the unmodified combined modules below. The [960 observations](edits.json) cover 24 rounds per workload. [Complete table](edits.csv).

Median microseconds per call, lower is better.

| Workload | A8 | A7 | A6 | PURO | COLI only | Rust | C++ | ARM64 | A8 / A7 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.049 | 1.055 | 1.056 | 1.306 | 2.340 | 0.967 | 0.795 | 0.881 | 1.006× [1.000, 1.020] |
| ClustMQ | 0.526 | 0.526 | 0.521 | 0.590 | 10.525 | 1.729 | 0.556 | 0.434 | 1.004× [0.993, 1.011] |
| ClustLog | 177.552 | 558.124 | 547.064 | 554.892 | 10660.285 | 174.827 | 166.048 | 149.501 | 3.035× [2.990, 3.147] |
| ClustWorld | 5.156 | 163.385 | 163.264 | 164.989 | 216.198 | 142.229 | 125.440 | 128.634 | 31.164× [30.914, 31.705] |
| Compiler graph | 18.253 | 16.139 | 15.439 | 16.196 | 25.837 | 12.264 | 9.946 | 8.754 | 0.878× [0.838, 0.897] |

Median process peak RSS in MiB, including the driver and input.

| Workload | A8 | A7 | A6 | PURO | COLI only | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.609 | 1.609 | 1.609 | 1.625 | 1.578 | 1.594 | 1.578 | 1.562 |
| ClustMQ | 1.609 | 1.625 | 1.625 | 1.625 | 1.672 | 1.625 | 1.609 | 1.594 |
| ClustLog | 5.609 | 5.609 | 5.625 | 5.625 | 5.680 | 5.625 | 5.609 | 5.594 |
| ClustWorld | 1.984 | 1.984 | 2.000 | 2.000 | 2.203 | 2.000 | 1.984 | 1.969 |
| Compiler graph | 1.734 | 1.734 | 1.719 | 1.734 | 1.719 | 1.734 | 1.734 | 1.688 |

**Why the difference is large.** ClustWorld can again combine 32 independent byte updates and the final weighted reduction. The selected ARM64 schedule uses dot products. The handwritten baseline still executes the updates. ClustLog can again search candidate matches and skip the rest of a matching record. Both Clust programs still execute the checked addition on the original continuation. The ARM64 and C++ controls have different arithmetic checks. The inputs intentionally keep their results in range.

### Graph layout check

The edited graph lost 12.20% throughput in the first rotation even though ARCO selected the same traversal. Changing the preceding code can move the linked function. The [follow-up](layout.json) repeats the original executables and puts the graph object first in two more links. All four run the same edited input in a single 48-round rotation. Addresses are symbol values before load-time relocation.

| Order | A7 address | A8 address | A7 µs | A8 µs | A8 / A7 [95%] |
| --- | --- | --- | ---: | ---: | ---: |
| Original | `0x0000000100040f0c` | `0x0000000100041470` | 16.393 | 19.393 | 0.854× [0.836, 0.873] |
| Graph first | `0x0000000100040154` | `0x0000000100040154` | 16.625 | 16.263 | 1.015× [0.997, 1.022] |

Throughput fell by 14.60% in the repeat with the original order. With the graph first, the 95% interval includes parity. The [object check](objects.json) reproduces the exact graph objects from this follow-up. Their IR differs only in the temporary source path in a diagnostic string. The instruction bytes agree. At a shared source path, both the IR and the full object match byte for byte. The measured loss depends on the surrounding link layout. These data do not isolate an instruction-cache or alignment mechanism. Keep the original result visible and retest whole binaries before enabling A8 by default.

## Unmodified programs

The [primary](a8.csv) and [equivalent](alt-a8.csv) modules each passed 1,040 answer checks. Both have the same IR and object hashes as the matching A7 control. The graph operation visits 2,130 vertices and 15,312 edges. The full compiler measurement appears separately below. Each source form uses 16 implementations, 48 rounds for the main five inputs and 32 for five more inputs. The 12,800 [primary](a8.json) and [equivalent](alt-a8.json) observations include the historical selectors. The CPU tables show microseconds per call.

### Primary source

| Workload | A8 | A7 | A6 | PURO | Rust | C++ | ARM64 | A8 / A7 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.059 | 1.057 | 1.073 | 1.311 | 0.983 | 0.863 | 0.882 | 0.998× [0.994, 1.003] |
| ClustMQ | 0.517 | 0.523 | 0.519 | 0.575 | 1.665 | 0.561 | 0.449 | 1.001× [0.999, 1.007] |
| ClustLog | 177.606 | 178.026 | 181.327 | 558.643 | 174.493 | 166.283 | 146.218 | 1.002× [0.998, 1.005] |
| ClustWorld | 5.173 | 5.329 | 5.296 | 164.081 | 144.820 | 128.204 | 129.722 | 1.019× [1.013, 1.030] |
| Compiler graph | 16.176 | 16.297 | 15.935 | 16.158 | 12.218 | 9.974 | 8.862 | 1.011× [0.995, 1.031] |

### Equivalent source

| Workload | A8 | A7 | A6 | PURO | Rust | C++ | ARM64 | A8 / A7 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.061 | 1.058 | 1.056 | 1.314 | 0.980 | 0.877 | 0.889 | 0.998× [0.995, 1.001] |
| ClustMQ | 0.521 | 0.527 | 0.518 | 1.776 | 1.694 | 0.558 | 0.437 | 1.004× [0.997, 1.011] |
| ClustLog | 179.923 | 182.766 | 182.592 | 553.578 | 175.486 | 166.624 | 152.934 | 1.000× [0.995, 1.007] |
| ClustWorld | 5.192 | 5.302 | 5.294 | 163.231 | 145.157 | 128.703 | 129.457 | 1.018× [1.008, 1.026] |
| Compiler graph | 16.247 | 16.076 | 16.234 | 16.322 | 12.281 | 9.999 | 8.817 | 0.991× [0.979, 1.001] |

### Primary process peak RSS in MiB

| Workload | A8 | A7 | A6 | PURO | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.609 | 1.609 | 1.594 | 1.594 | 1.578 | 1.594 | 1.578 |
| ClustMQ | 1.609 | 1.609 | 1.609 | 1.609 | 1.625 | 1.625 | 1.609 |
| ClustLog | 5.609 | 5.594 | 5.594 | 5.609 | 5.609 | 5.625 | 5.609 |
| ClustWorld | 1.984 | 1.969 | 1.969 | 1.984 | 1.984 | 2.000 | 1.984 |
| Compiler graph | 1.719 | 1.719 | 1.703 | 1.719 | 1.734 | 1.734 | 1.703 |

The CSVs include RSS for every variant. The differences between A8 and PURO on these unmodified programs include all earlier semantic changes. The COLI-only execution control is included in the edited suite and in Todo. The original CPU rotations retain the pinned PURO, Rust, C++ and ARM64 controls.

## Todo Backend

The [concurrent rotation](a8-http.csv) covers 2,272 samples and 399,343,616 verified responses over private socket pairs with in-memory storage. PostgreSQL and external TCP are outside this run. HTTP uses 24 rounds per case, including short CRUD from 1 to 1,024 connections. At 1,024 connections each long CRUD sample has 917,504 requests and each long GET or binary sample has 229,376. [Raw metrics](a8-http.json) include per-process CPU time and latency percentiles.

### HTTP at 1,024 connections

Throughput is requests per second. Latencies are per-run p99 medians in milliseconds. Peak server RSS is in MiB. PURO and A3 share an executable. The ARM64 server handles a narrower HTTP grammar. The ARM64 codec under Hyper is a separate control.

| Server | CRUD/s | p99 ms | MiB | GET/s | p99 ms | MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| A8 | 990,503 | 1.099 | 13.80 | 987,223 | 1.082 | 13.73 |
| A7 | 990,728 | 1.097 | 13.81 | 987,810 | 1.081 | 13.73 |
| A6 | 987,138 | 1.090 | 13.81 | 987,761 | 1.066 | 13.75 |
| F3 | 991,484 | 1.087 | 13.80 | 986,594 | 1.071 | 13.73 |
| F2 | 988,432 | 1.095 | 13.81 | 987,320 | 1.070 | 13.75 |
| F1 | 906,111 | 1.313 | 14.04 | 974,880 | 1.079 | 13.97 |
| PURO / A3 | 624,536 | 1.884 | 15.18 | 624,810 | 1.697 | 15.12 |
| COLI only | 413,896 | 2.802 | 15.25 | 421,232 | 2.493 | 15.05 |
| Rust Hyper | 438,147 | 2.620 | 28.55 | 476,872 | 2.252 | 28.48 |
| ARM64 | 878,310 | 1.216 | 7.83 | 876,034 | 1.201 | 7.83 |
| Hyper + ARM64 codec | 452,564 | 2.517 | 28.48 | 485,604 | 2.222 | 28.45 |
| Manual R12 | 972,205 | 1.152 | 13.80 | 972,976 | 1.082 | 13.75 |

| A8 relative to | CRUD throughput [95%] | GET throughput [95%] |
| --- | ---: | ---: |
| A7 | -0.25% [-0.69, +0.16] | -0.00% [-0.23, +0.66] |
| A6 | +0.10% [-0.53, +0.46] | +0.21% [-0.25, +0.71] |
| PURO / A3 | +58.72% [+57.25, +61.90] | +57.48% [+54.31, +58.91] |
| COLI only | +139.26% [+138.12, +140.71] | +135.03% [+133.42, +135.79] |
| Rust Hyper | +125.95% [+124.16, +127.35] | +106.59% [+105.92, +108.48] |
| ARM64 | +12.52% [+12.12, +13.65] | +13.07% [+12.26, +13.32] |
| Hyper + ARM64 codec | +118.83% [+117.22, +120.09] | +103.27% [+101.39, +104.57] |
| Manual R12 | +1.75% [+1.46, +2.51] | +1.29% [+0.97, +1.66] |

### Binary records at 1,024 connections

The framed service has its own eight implementations and 32 rounds. Only matching binary protocol controls enter the comparison.

| Server | Records/s | p99 ms | MiB | A8 relative throughput [95%] |
| --- | ---: | ---: | ---: | ---: |
| A8 | 1,111,818 | 0.951 | 8.45 | +0.00% [+0.00, +0.00] |
| A7 | 1,112,112 | 0.954 | 8.44 | -0.11% [-0.46, +0.09] |
| A6 | 1,111,385 | 0.958 | 8.44 | +0.10% [-0.10, +0.44] |
| F3 | 1,111,612 | 0.961 | 8.45 | +0.06% [-0.40, +0.58] |
| F2 | 1,093,984 | 0.982 | 8.39 | +1.51% [+1.20, +2.23] |
| F1 | 1,110,578 | 0.958 | 8.52 | +0.19% [-0.24, +0.52] |
| Queued | 793,710 | 1.580 | 9.53 | +39.78% [+39.32, +40.33] |
| Manual R12 | 1,089,904 | 0.983 | 8.42 | +1.93% [+1.37, +2.41] |

### Standalone replay

The [standalone run](replay.csv) measures routing, storage, transport and cleanup without concurrent sockets. Inputs and response digests match A7. The [raw observations](replay.json) cover 52 CRUD and 26 steady rounds. These process timings include startup and teardown. Every A8 and A7 application emission has the same IR hash.

| Mode | CRUD/s | CRUD MiB | Steady/s | Steady MiB |
| --- | ---: | ---: | ---: | ---: |
| A8 | 2,015,331 | 1.72 | 4,140,549 | 1.39 |
| A7 | 2,086,432 | 1.72 | 4,118,207 | 1.39 |
| A6 | 2,090,819 | 1.73 | 4,123,128 | 1.41 |
| A5 | 2,078,298 | 1.73 | 4,119,039 | 1.41 |
| A4 | 2,109,608 | 1.73 | 4,132,896 | 1.39 |
| F3 | 2,118,142 | 1.73 | 4,123,842 | 1.39 |
| F2 | 2,133,212 | 1.73 | 4,131,713 | 1.41 |
| F1 | 2,126,354 | 1.73 | 4,137,108 | 1.39 |
| A3 | 2,100,742 | 1.72 | 4,125,940 | 1.41 |
| PURO | 2,122,163 | 1.73 | 4,119,356 | 1.41 |
| COLI only | 1,712,640 | 1.73 | 2,877,218 | 1.39 |
| Rust Hyper | 48,103 | 4.34 | 54,036 | 3.75 |
| ARM64 | 1,734,241 | 1.61 | 3,344,575 | 1.36 |

The first short CRUD rotation measured A8 / A7 at 0.983× [0.966, 0.991]. The A8, A7 and F3 executables have byte-identical instruction sections. In a separate [process repeat](parity.json), each of the six possible launch orders occurs 20 times. Every response was verified. The resulting throughput ratios are 1.002× [0.998, 1.006] against A7 and 1.008× [1.005, 1.012] against F3. Do not assign process-level differences to an instruction change.

## Compilation time and memory

macOS-26.6.2-arm64-arm-64bit · Apple clang version 21.0.0 (clang-2100.1.1.101) · rustc 1.100.0 (0ef1bc386 2026-11-09). Each cell shows median elapsed milliseconds / median peak RSS in MiB. The [native build study](builds.csv) has 938 [observations](builds.json). Each pair starts in a fresh directory with warm filesystem caches. Five kernels build to separate native objects. Todo includes final linking. Existing Rust dependencies and the Clust C transport are outside the timer. The paired edit adds one to the returned CPU answer or changes Todo capacity from 4,096 to 4,095. Each untimed pair checks both versions.

Clust runs checked LLVM emission and Clang. Rust uses a fresh incremental directory per pair and reuses it for the edit. The other implementations recompile. Child peaks come from `wait4`. For a multi-step build the elapsed times are summed and the largest step peak is retained. These peaks measure compiler processes separately from the running program. There are nine pairs per implementation on each CPU kernel and eight on Todo. The suite has no C++ Todo implementation.

### Fresh build

| Workload | A8 | A7 | A6 | F3 | PURO | COLI only | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 46.82 / 39.17 | 44.51 / 39.09 | 44.09 / 39.16 | 43.95 / 39.09 | 44.73 / 39.34 | 45.14 / 39.41 | 39.90 / 94.50 | 253.43 / 105.05 | 20.85 / 21.47 |
| ClustMQ | 53.12 / 42.14 | 52.91 / 42.19 | 53.39 / 42.12 | 53.29 / 42.16 | 51.64 / 42.08 | 48.75 / 39.88 | 41.34 / 95.70 | 255.91 / 106.70 | 20.39 / 21.44 |
| ClustLog | 51.57 / 40.94 | 52.66 / 40.94 | 52.00 / 40.92 | 51.34 / 40.94 | 50.53 / 40.80 | 52.76 / 39.94 | 40.90 / 94.44 | 249.47 / 104.09 | 20.72 / 21.44 |
| ClustWorld | 58.05 / 42.91 | 58.65 / 42.88 | 58.00 / 42.88 | 57.87 / 42.91 | 52.30 / 41.27 | 50.14 / 41.20 | 109.81 / 102.06 | 309.19 / 115.98 | 20.19 / 21.45 |
| Compiler graph | 69.77 / 42.03 | 67.15 / 42.09 | 66.34 / 42.03 | 66.73 / 42.05 | 65.68 / 42.09 | 73.08 / 43.56 | 57.64 / 102.44 | 278.04 / 110.09 | 21.04 / 21.45 |
| Todo Backend | 336.76 / 61.09 | 337.62 / 61.04 | 336.25 / 61.09 | 336.01 / 61.08 | 335.65 / 61.03 | 313.84 / 59.25 | 479.36 / 233.52 | – | 38.28 / 33.97 |

### Build after a source edit

| Workload | A8 | A7 | A6 | F3 | PURO | COLI only | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 44.95 / 39.14 | 44.28 / 39.16 | 44.54 / 39.17 | 44.06 / 39.17 | 44.89 / 39.34 | 45.24 / 39.42 | 41.46 / 96.52 | 262.60 / 104.95 | 19.87 / 21.44 |
| ClustMQ | 53.03 / 42.19 | 53.02 / 42.17 | 53.15 / 42.20 | 53.34 / 42.22 | 51.57 / 42.11 | 48.94 / 39.88 | 42.41 / 98.03 | 252.73 / 106.72 | 19.35 / 21.44 |
| ClustLog | 53.02 / 40.97 | 50.32 / 40.80 | 50.98 / 40.81 | 50.08 / 40.81 | 50.89 / 40.84 | 52.80 / 39.97 | 41.03 / 93.64 | 246.49 / 104.08 | 19.82 / 21.44 |
| ClustWorld | 58.42 / 42.95 | 52.15 / 41.31 | 52.43 / 41.38 | 52.42 / 41.38 | 52.07 / 41.36 | 50.41 / 41.20 | 109.19 / 103.72 | 307.65 / 115.97 | 19.37 / 21.44 |
| Compiler graph | 67.62 / 42.09 | 67.73 / 42.09 | 65.29 / 42.03 | 67.05 / 42.08 | 66.87 / 42.09 | 74.19 / 43.53 | 56.76 / 102.78 | 289.09 / 110.08 | 19.61 / 21.45 |
| Todo Backend | 336.47 / 61.09 | 336.85 / 61.04 | 336.00 / 61.01 | 335.62 / 60.91 | 336.06 / 61.09 | 313.98 / 59.25 | 198.73 / 141.32 | – | 38.17 / 33.97 |

### Build cost of A8 relative to A7

Positive values mean a longer build or larger peak. Wall-time changes use matched rounds. Memory differences are differences between medians in MiB.

| Workload | Fresh time [95%] | RSS | Edited time [95%] | RSS |
| --- | ---: | ---: | ---: | ---: |
| ClustKV | -0.82% [-1.59, +9.78] | +0.08 | +1.38% [+0.67, +5.08] | -0.02 |
| ClustMQ | -0.08% [-1.65, +0.93] | -0.05 | +0.07% [-1.31, +1.38] | +0.02 |
| ClustLog | -1.35% [-4.15, +3.64] | +0.00 | +4.54% [+2.96, +7.30] | +0.17 |
| ClustWorld | -0.63% [-0.91, +1.22] | +0.03 | +11.97% [+11.39, +13.41] | +1.64 |
| Compiler graph | +0.07% [-1.64, +3.90] | -0.06 | -0.77% [-2.28, +1.06] | +0.00 |
| Todo Backend | +0.02% [-0.97, +0.53] | +0.05 | -0.19% [-0.83, +1.40] | +0.05 |

Keeping the fast schedule after the edit costs 6.27 ms and 1.64 MiB more on ClustWorld and 2.70 ms and 0.17 MiB more on ClustLog by differences of medians. The standalone Todo build takes about 337 ms for both A7 and A8 with a 61 MiB peak. Rust uses a larger peak and its incremental rebuild is faster in this case.

### Checked LLVM emission

These [timings](cost.csv) stop at LLVM IR, before native optimization or linking. Each [module](cost.json) has 27 measured rounds per mode. The two CPU modules each contain five exports. Units are milliseconds / MiB.

| Module | A8 | A7 | A6 | F3 | Default PURO | COLI only |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| HTTP handlers | 53.39 / 26.17 | 53.30 / 26.17 | 53.30 / 26.19 | 53.05 / 26.16 | 50.72 / 25.78 | 48.82 / 25.34 |
| Standalone Todo | 79.05 / 30.83 | 79.02 / 30.81 | 79.15 / 30.83 | 78.84 / 30.83 | 78.52 / 30.77 | 75.97 / 30.31 |
| Five kernels | 31.25 / 19.95 | 31.23 / 19.98 | 31.28 / 19.92 | 31.08 / 19.91 | 30.56 / 19.77 | 28.74 / 19.30 |
| Equivalent kernels | 32.24 / 20.09 | 32.34 / 20.11 | 32.34 / 20.16 | 32.17 / 20.08 | 31.55 / 20.02 | 29.67 / 19.55 |

### Full compiler

The [bootstrap check](bootstrap.json) measures checked emission of the compiler driver from a package of 160 sources. The same release compiler runs every selector in each of three balanced rounds. The sample is small. These times exclude building the CLI and the later Clang step used for reproduction.

| Compiler setting | Median seconds | Median peak MiB | IR bytes |
| --- | ---: | ---: | ---: |
| A8 | 21.331 | 2,656.75 | 219,214,439 |
| A7 | 21.344 | 2,655.61 | 219,214,439 |
| Default PURO | 21.406 | 2,650.03 | 219,226,651 |

The compiler rebuilt with Clang from the A8 output reproduced all 219,214,439 bytes of its own IR and 10 other modules. The bootstrap review retains P8 and P9. The new input differs from the module previously approved for the other patches.

## Correctness and scope

The [inventory](parity.json) covers 86 programs. The default and A7 retain their earlier IR, status and diagnostics. A8 matches A7 acceptance and diagnostics. A7 and A8 emitted identical IR throughout this inventory. Independent models for sieve, edit distance, histogram and radix sort check four cases each, including a source edit.

The [continuation checks](continuations.json) cover 1,536 results across both selectors, including empty inputs, overlapping records, vector tails, arithmetic on either side of the result, and both exits of a branch. Eight diagnostic runs check empty success and nonempty checked overflow by intercepting abort only in test executables. The [word-sum case](../../../universality/fragments.cl) also observes the final induction variable for 17 lengths under each selector, including 15, 16, 65,537 and 65,538.

All 238 release command tests, seven CLI and compiler-mode checks, and eight framed runtime tests passed. The selector regression accepts `a8` and rejects `a8-extra`. The native proof invalidation test passed with the A8 selector. The native compiler entry point also passed type checking. The [archive verifier](verify.py) reproduced all seven CSV tables from the raw observations and checked the control hashes.

The implementation handles one proven region per function within the existing input and output contracts. A8.2 will consider additional entries and live values. Composition and summary reuse remain separate experiments. The ordinary native PURO release remains the default.
