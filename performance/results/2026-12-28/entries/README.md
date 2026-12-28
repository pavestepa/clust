# A8.2 · Internal entries and live loop outputs

28 December 2026 · [Current plan](../../../../docs/native-compiler-checkpoints.md#a8--independent-computation-fragments) · [Compiler contract](../../../../docs/semantic-planning.md#a82-internal-entries-and-additional-outputs) · [A8.1](../fragments/README.md) · [Reproduction](../../../universality/README.md#a82-internal-entries) · [Verifier](verify.py)

**Keep A8.2 opt-in.** A loop can now retain its fast implementation after an early return or a branch. The consumer may also observe proven terminal counters. On the guarded variants, A8.2 achieved 30.66× A8.1 throughput on ClustWorld and 2.96× on ClustLog. The two unchanged source forms and the earlier checked `+ 1` edits produce identical A8.1 and A8.2 objects at the same path. The HTTP and framed executables also match. These comparisons separate newly covered programs from the performance of existing optimizations.

A8.1 uses `CLUST_SEMANTIC=a8` and A8.2 uses `CLUST_SEMANTIC=a8.2`. Native PURO remains the default. All timings come from one Darwin ARM64 host. CPU times are median microseconds per call, lower is better. Throughput ratios are medians of paired per-round ratios. Values above 1 favor A8.2. The ratio of two time medians may differ. Intervals use 5,000 bootstrap resamples and describe variation within a single run. Runtime RSS and build RSS refer to separate processes.

## New paths with observable loop counters

The [guarded programs](../../../universality/entry_focus.py) return 61 for a singleton input. Otherwise ClustWorld returns the weighted result plus the number of updates and the final reduction index. ClustLog returns the count plus the terminal scan offset. The handwritten implementations compute the same observable counters. Every implementation must give the correct answer for all 1,040 inputs before timing. The three other workloads retain the checked `+ 1` edit as controls.

Each program links the five isolated objects into a common Rust driver. The graph is first to control the layout sensitivity found in A8.1. The [raw observations](guard.json) record its symbol position, the decision logs, 27 measured rounds per implementation, 1,215 runtime observations and 162 separate builds of the two changed cases. See the [complete comparison](guard.csv).

| Workload | A8.2 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 | A8.2 / A8.1 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.052 | 1.047 | 1.051 | 1.308 | 2.296 | 0.977 | 0.849 | 0.866 | 1.000× [0.987, 1.002] |
| ClustMQ | 0.517 | 0.522 | 0.517 | 0.576 | 10.963 | 1.652 | 0.556 | 0.433 | 1.000× [0.998, 1.006] |
| ClustLog | 177.471 | 526.004 | 530.941 | 529.879 | 10661.108 | 174.350 | 165.645 | 146.283 | 2.962× [2.957, 2.998] |
| ClustWorld | 5.169 | 160.527 | 161.577 | 160.095 | 209.741 | 140.872 | 125.165 | 128.460 | 30.665× [30.365, 31.275] |
| Compiler graph | 16.240 | 16.182 | 15.675 | 15.839 | 25.961 | 12.229 | 9.535 | 8.729 | 0.971× [0.957, 1.008] |

The original handwritten World kernel performs all 32 updates. Clust combines them before its weighted dot products. The scan can skip the remainder of a matching record and recover the final offset with one last-byte check on nonempty input. The references differ in arithmetic checking, so timed inputs keep all results in range.

### Peak runtime RSS in MiB

| Workload | A8.2 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.625 | 1.625 | 1.625 | 1.625 | 1.594 | 1.594 | 1.578 | 1.562 |
| ClustMQ | 1.625 | 1.625 | 1.625 | 1.609 | 1.688 | 1.625 | 1.625 | 1.609 |
| ClustLog | 5.609 | 5.625 | 5.625 | 5.609 | 5.672 | 5.625 | 5.609 | 5.594 |
| ClustWorld | 1.984 | 2.000 | 2.000 | 1.984 | 2.219 | 2.000 | 1.984 | 1.969 |
| Compiler graph | 1.734 | 1.734 | 1.734 | 1.734 | 1.719 | 1.734 | 1.734 | 1.688 |

### Cost of compiling the guarded functions

Each cell reports median native object build time in milliseconds / peak RSS in MiB. Nine fresh builds per implementation exclude host linking. The compilation table later in this report also covers the original source and the A8.1 edit.

| Workload | A8.2 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustWorld | 57.79 / 42.89 | 52.16 / 41.39 | 51.87 / 41.42 | 51.97 / 41.39 | 49.65 / 41.42 | 107.17 / 102.25 | 303.48 / 114.83 | 20.13 / 21.44 |
| ClustLog | 50.68 / 41.00 | 49.42 / 40.89 | 49.70 / 40.91 | 49.12 / 40.89 | 51.56 / 40.03 | 42.12 / 95.81 | 240.69 / 104.42 | 20.44 / 21.44 |

The new paths cost 5.62 ms and 1.50 MiB more to build for ClustWorld and 1.27 ms and 0.11 MiB more for ClustLog, by differences of medians. Most of the extra time is in Clang. Each row below gives the median of each step separately, so step times need not sum to the median total. Object sizes include all sections.

| Workload | Mode | Emit ms | Clang ms | Object bytes |
| --- | --- | ---: | ---: | ---: |
| ClustWorld | A8.2 | 18.36 | 39.33 | 5,456 |
| ClustWorld | A8.1 | 18.41 | 33.75 | 3,504 |
| ClustLog | A8.2 | 18.05 | 32.60 | 4,240 |
| ClustLog | A8.1 | 18.32 | 30.98 | 4,048 |

At the measured input sizes, dividing the additional median build time by the reduction in median time per call gives about 36 calls for ClustWorld and 4 for ClustLog. This estimate excludes linking. It does not predict the payoff on short inputs or when the early return is common.

### Independent checks and isolated timing

The [differential checks](cases.json) include 2,748 values from 12 input programs under A8.1 and A8.2. Cases include a prior loop, optional execution, branch joins, a zero update count, a second separator, empty inputs and 17 lengths around the typed sum thresholds. Eight diagnostic process runs verify that a singleton still returns early and an overflowing consumer still fails. Only those test executables redirect the abort. The table shows separate 24-round in-process calls through a C driver. The word case builds an array of 65,538 maximal words and observes the terminal index.

| Guarded function | A8.2 µs | A8.1 µs | A8.2 / A8.1 [95%] |
| --- | ---: | ---: | ---: |
| Weighted fold | 5.677 | 171.644 | 29.340× [28.605, 30.429] |
| Record count | 175.776 | 521.139 | 2.965× [2.961, 2.967] |
| Typed sum | 27.021 | 44.245 | 1.628× [1.614, 1.650] |

## Established comparisons

The [existing edit](edits.csv) adds one to all five final results. Its [raw data](edits.json) include 27 rounds, the frozen control binaries and same-path hashes for both the LLVM IR and native objects.

| Workload | A8.2 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 | A8.2 / A8.1 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.000 | 1.008 | 1.005 | 1.232 | 2.196 | 0.927 | 0.762 | 0.865 | 1.007× [1.000, 1.014] |
| ClustMQ | 0.512 | 0.512 | 0.512 | 0.566 | 10.354 | 1.658 | 0.550 | 0.430 | 1.000× [0.999, 1.000] |
| ClustLog | 176.441 | 176.452 | 526.263 | 524.319 | 10431.609 | 174.400 | 165.714 | 145.208 | 1.001× [0.999, 1.001] |
| ClustWorld | 5.136 | 5.122 | 154.410 | 159.361 | 202.523 | 135.665 | 120.767 | 121.414 | 0.997× [0.996, 1.004] |
| Compiler graph | 18.061 | 17.901 | 15.501 | 15.766 | 24.372 | 11.515 | 9.812 | 8.633 | 0.989× [0.929, 1.019] |

In this rotation the graph links last. Its A8.2 / A8.1 ratio was 0.989× [0.929, 1.019]. With the graph linked first in the guarded rotation the ratio was 0.971× [0.957, 1.008]. Both intervals include one. The graph code matches A8.1, and it remains slower than Rust, C++ and the handwritten graph. The two rotations differ in their other functions as well as in link order.

The [primary](a8.2.csv) and [equivalent](alt-a8.2.csv) programs each pass 1,040 independent checks. The [first](a8.2.json) and [second](alt-a8.2.json) rotations cover 14,450 observations, including five additional inputs. There are 17 implementations, 51 rounds on each main input and 34 on each variation. The graph visits 2,130 vertices and 15,312 edges. The full compiler runs separately below. The CPU tables include native language baselines. All CSVs also include process peak RSS.

### Primary source

| Workload | A8.2 | A8.1 | A7 | PURO | Rust | C++ | ARM64 | A8.2 / A8.1 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.009 | 1.022 | 1.028 | 1.241 | 0.944 | 0.834 | 0.859 | 1.005× [1.001, 1.010] |
| ClustMQ | 0.512 | 0.512 | 0.512 | 0.566 | 1.639 | 0.550 | 0.431 | 1.000× [0.999, 1.000] |
| ClustLog | 176.693 | 176.714 | 176.589 | 525.684 | 173.723 | 165.535 | 145.174 | 1.000× [0.999, 1.002] |
| ClustWorld | 5.132 | 5.130 | 5.131 | 153.480 | 135.766 | 120.576 | 121.264 | 1.000× [0.995, 1.002] |
| Compiler graph | 15.780 | 15.676 | 15.569 | 15.423 | 11.506 | 9.627 | 8.609 | 1.005× [0.983, 1.034] |

### Equivalent source

| Workload | A8.2 | A8.1 | A7 | PURO | Rust | C++ | ARM64 | A8.2 / A8.1 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.025 | 1.027 | 1.032 | 1.248 | 0.953 | 0.839 | 0.861 | 0.999× [0.995, 1.007] |
| ClustMQ | 0.511 | 0.511 | 0.511 | 1.699 | 1.639 | 0.550 | 0.431 | 1.000× [0.999, 1.002] |
| ClustLog | 176.292 | 176.327 | 176.337 | 524.965 | 173.671 | 165.551 | 145.204 | 1.000× [0.999, 1.000] |
| ClustWorld | 5.139 | 5.314 | 5.308 | 153.400 | 136.705 | 120.831 | 121.839 | 1.025× [1.013, 1.046] |
| Compiler graph | 15.753 | 15.711 | 15.527 | 15.754 | 11.578 | 9.616 | 8.607 | 0.998× [0.981, 1.013] |

### Primary runtime peak RSS in MiB

| Workload | A8.2 | A8.1 | A7 | PURO | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.594 | 1.609 | 1.609 | 1.594 | 1.578 | 1.594 | 1.578 |
| ClustMQ | 1.609 | 1.609 | 1.609 | 1.609 | 1.625 | 1.625 | 1.609 |
| ClustLog | 5.594 | 5.609 | 5.594 | 5.609 | 5.609 | 5.625 | 5.609 |
| ClustWorld | 1.969 | 1.984 | 1.969 | 1.984 | 1.984 | 2.000 | 1.984 |
| Compiler graph | 1.719 | 1.719 | 1.719 | 1.719 | 1.734 | 1.734 | 1.703 |

### Graph layout check

The [controlled repeat](layout.json) uses the guarded source across all four executables. For each selector the [linker test](../../../universality/entry_layout.py) moves the graph from first to last while retaining the same five objects. Only the Log and World objects differ between selectors. All four executables passed the 1,040-answer check. Each placement had 48 matched rounds. The addresses below are link-time symbol addresses.

| Graph placement | A8.2 address | A8.1 address | A8.2 µs | A8.1 µs | A8.2 throughput vs A8.1 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: |
| First | `0x100040154` | `0x100040154` | 16.109 | 15.645 | -2.61% [-5.06, -0.03] |
| Last | `0x1000414b4` | `0x100040f30` | 15.708 | 16.193 | +3.64% [+0.16, +6.84] |

The paired difference changes sign with link order. Even with the graph at the same address the other code differs. The measurements do not identify a consistent graph speedup or loss attributable to A8.2. Keep both placements when reviewing future changes.

## Todo Backend

The [concurrent rotation](a8.2-http.csv) covers 2,690 samples and 474,077,184 verified responses over private socket pairs with in-memory storage. PostgreSQL and external TCP are outside this run. HTTP uses 26 rounds per case, including short CRUD from 1 to 1,024 connections. At 1,024 connections each long CRUD sample has 917,504 requests and each long GET or binary sample has 229,376. [Raw metrics](a8.2-http.json) include per-process CPU time and latency percentiles.

### HTTP at 1,024 connections

Throughput is requests per second. Latencies are per-run p99 medians in milliseconds. Peak server RSS is in MiB. PURO and A3 share an executable. The ARM64 server handles a narrower HTTP grammar. The ARM64 codec under Hyper is a separate control.

| Server | CRUD/s | p99 ms | MiB | GET/s | p99 ms | MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| A8.2 | 997,336 | 1.060 | 13.81 | 991,214 | 1.057 | 13.73 |
| A8.1 | 996,728 | 1.061 | 13.82 | 992,614 | 1.058 | 13.73 |
| A7 | 999,313 | 1.062 | 13.81 | 991,769 | 1.056 | 13.73 |
| A6 | 997,412 | 1.062 | 13.80 | 993,854 | 1.053 | 13.75 |
| F3 | 996,160 | 1.062 | 13.80 | 994,300 | 1.050 | 13.73 |
| F2 | 997,861 | 1.064 | 13.81 | 993,035 | 1.053 | 13.75 |
| F1 | 909,535 | 1.296 | 14.03 | 977,422 | 1.064 | 14.00 |
| PURO / A3 | 631,112 | 1.845 | 15.18 | 636,548 | 1.660 | 15.16 |
| COLI only | 419,468 | 2.733 | 15.24 | 425,556 | 2.458 | 15.05 |
| Rust Hyper | 450,280 | 2.499 | 28.52 | 492,965 | 2.130 | 28.47 |
| ARM64 | 888,215 | 1.188 | 7.83 | 880,322 | 1.185 | 7.83 |
| Hyper + ARM64 codec | 463,436 | 2.403 | 28.50 | 497,920 | 2.103 | 28.47 |
| Manual R12 | 969,894 | 1.149 | 13.80 | 975,742 | 1.071 | 13.77 |

| A8.2 relative to | CRUD throughput [95%] | GET throughput [95%] |
| --- | ---: | ---: |
| A8.1 | +0.15% [-0.0042, +0.44] | -0.15% [-0.53, +0.40] |
| A7 | +0.09% [-0.07, +0.31] | +0.11% [-0.59, +0.55] |
| PURO / A3 | +58.02% [+57.40, +58.96] | +55.09% [+52.97, +56.97] |
| COLI only | +137.38% [+136.39, +138.46] | +132.09% [+130.93, +134.71] |
| Rust Hyper | +121.47% [+120.94, +121.85] | +101.54% [+99.84, +103.26] |
| ARM64 | +12.37% [+11.83, +12.97] | +12.89% [+12.09, +13.16] |
| Hyper + ARM64 codec | +115.40% [+114.48, +116.00] | +98.95% [+97.14, +100.57] |
| Manual R12 | +2.79% [+2.39, +3.40] | +1.49% [+1.25, +1.99] |

The paired CRUD interval against A8.1 includes zero. The gain over PURO includes the earlier automatic service optimizations. A8.2 did not change the service executable.

### Binary records at 1,024 connections

The framed service has nine implementations and 36 rounds. Only matching binary protocol controls enter the comparison.

| Server | Records/s | p99 ms | MiB | A8.2 relative throughput [95%] |
| --- | ---: | ---: | ---: | ---: |
| A8.2 | 1,114,313 | 0.946 | 8.44 | +0.00% [+0.00, +0.00] |
| A8.1 | 1,112,578 | 0.948 | 8.44 | +0.02% [-0.21, +0.29] |
| A7 | 1,114,392 | 0.947 | 8.44 | +0.10% [-0.09, +0.33] |
| A6 | 1,113,319 | 0.944 | 8.44 | -0.06% [-0.28, +0.28] |
| F3 | 1,115,246 | 0.943 | 8.44 | -0.01% [-0.32, +0.25] |
| F2 | 1,096,480 | 0.971 | 8.39 | +1.47% [+1.15, +1.80] |
| F1 | 1,116,841 | 0.945 | 8.50 | -0.13% [-0.72, +0.11] |
| Queued | 796,886 | 1.581 | 9.51 | +39.71% [+39.26, +40.09] |
| Manual R12 | 1,089,455 | 0.983 | 8.41 | +2.08% [+1.68, +2.53] |

### Standalone replay

The [standalone run](replay.csv) measures routing, storage, transport and cleanup without concurrent sockets. Inputs and response digests match A8.1. The [raw observations](replay.json) cover 56 CRUD and 28 steady rounds. These process timings include startup and teardown.

| Mode | CRUD/s | CRUD MiB | Steady/s | Steady MiB |
| --- | ---: | ---: | ---: | ---: |
| A8.2 | 2,272,701 | 1.73 | 4,203,480 | 1.41 |
| A8.1 | 2,291,428 | 1.72 | 4,237,216 | 1.39 |
| A7 | 2,282,860 | 1.72 | 4,208,812 | 1.39 |
| A6 | 2,302,436 | 1.73 | 4,219,302 | 1.41 |
| A5 | 2,292,554 | 1.73 | 4,203,730 | 1.41 |
| A4 | 2,290,503 | 1.73 | 4,221,124 | 1.39 |
| F3 | 2,300,066 | 1.73 | 4,244,304 | 1.39 |
| F2 | 2,318,072 | 1.73 | 4,203,866 | 1.41 |
| F1 | 2,297,724 | 1.73 | 4,230,425 | 1.39 |
| A3 | 2,293,506 | 1.72 | 4,201,356 | 1.41 |
| PURO | 2,323,255 | 1.73 | 4,210,859 | 1.41 |
| COLI only | 1,841,888 | 1.73 | 2,913,753 | 1.39 |
| Rust Hyper | 49,585 | 4.33 | 53,803 | 3.75 |
| ARM64 | 1,949,571 | 1.61 | 3,477,032 | 1.36 |

The short CRUD rotation measured A8.2 / A8.1 at 0.997× [0.987, 1.003]. The executables for A8.2, A8.1 and F3 have identical instruction sections. In a separate [process repeat](parity.json), each of the six possible launch orders occurs 20 times. Every response was verified. The resulting throughput ratios are 0.997× [0.992, 1.001] against A8.1 and 1.000× [0.997, 1.004] against F3.

## Compilation time and memory

macOS-26.6.2-arm64-arm-64bit · Apple clang version 21.0.0 (clang-2100.1.1.101) · rustc 1.100.0 (0ef1bc386 2026-11-09). Each cell shows median elapsed milliseconds / median peak RSS in MiB. The [native build study](builds.csv) has 1,162 [observations](builds.json). Each pair starts in a fresh directory with warm filesystem caches. Five kernels build to separate native objects. Todo includes final linking. Existing Rust dependencies and the Clust C transport are outside the timer. The paired edit adds one to the returned CPU answer or changes Todo capacity from 4,096 to 4,095. Each untimed pair checks both versions.

Clust runs checked LLVM emission and Clang. Rust uses a fresh incremental directory per pair and reuses it for the edit. The other implementations recompile. Child peaks come from `wait4`. For a multi-step build the elapsed times are summed and the largest step peak is retained. These peaks measure compiler processes separately from the running program. There are ten pairs per implementation on each CPU kernel and nine on Todo. The suite has no C++ Todo implementation.

### Fresh build

| Workload | A8.2 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 42.83 / 39.13 | 42.79 / 39.18 | 42.86 / 39.16 | 43.79 / 39.32 | 43.37 / 39.41 | 39.46 / 93.91 | 240.85 / 105.04 | 20.39 / 21.46 |
| ClustMQ | 51.99 / 42.17 | 52.92 / 42.17 | 52.34 / 42.17 | 50.68 / 42.10 | 48.29 / 39.89 | 41.00 / 95.15 | 249.48 / 106.72 | 20.47 / 21.45 |
| ClustLog | 50.26 / 40.93 | 50.59 / 40.92 | 50.41 / 40.98 | 48.30 / 40.77 | 50.22 / 39.91 | 39.42 / 94.34 | 237.89 / 104.16 | 20.40 / 21.45 |
| ClustWorld | 57.27 / 42.87 | 56.95 / 42.87 | 56.85 / 42.82 | 51.06 / 41.24 | 49.15 / 41.20 | 107.11 / 102.08 | 298.99 / 115.98 | 20.65 / 21.45 |
| Compiler graph | 64.03 / 42.09 | 64.71 / 42.07 | 64.45 / 42.08 | 63.81 / 42.08 | 71.28 / 43.49 | 56.30 / 102.39 | 260.89 / 110.05 | 20.36 / 21.45 |
| Todo Backend | 332.25 / 60.95 | 330.97 / 61.09 | 327.38 / 60.95 | 335.04 / 61.03 | 307.90 / 59.33 | 478.01 / 233.86 | – | 38.23 / 33.95 |

### Build after a source edit

| Workload | A8.2 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 43.01 / 39.14 | 42.88 / 39.16 | 43.27 / 39.16 | 44.02 / 39.33 | 43.63 / 39.44 | 40.85 / 96.41 | 236.01 / 105.00 | 19.21 / 21.45 |
| ClustMQ | 51.89 / 42.21 | 52.55 / 42.19 | 52.18 / 42.20 | 50.83 / 42.14 | 48.84 / 39.88 | 42.28 / 97.80 | 251.88 / 106.75 | 19.26 / 21.45 |
| ClustLog | 50.21 / 40.91 | 50.56 / 40.98 | 48.74 / 40.78 | 48.41 / 40.77 | 50.69 / 39.97 | 39.49 / 93.44 | 236.74 / 104.13 | 19.35 / 21.45 |
| ClustWorld | 57.18 / 42.97 | 57.71 / 42.93 | 51.52 / 41.34 | 51.49 / 41.35 | 49.74 / 41.20 | 106.34 / 103.72 | 303.28 / 115.93 | 19.33 / 21.45 |
| Compiler graph | 64.65 / 42.13 | 64.75 / 42.15 | 64.54 / 42.10 | 64.64 / 42.11 | 70.72 / 43.52 | 55.88 / 102.78 | 259.43 / 110.07 | 19.23 / 21.45 |
| Todo Backend | 334.18 / 61.08 | 329.85 / 60.92 | 334.12 / 61.09 | 329.13 / 60.88 | 306.27 / 59.33 | 195.73 / 141.30 | – | 37.67 / 33.92 |

### Build cost of A8.2 relative to A8.1

Positive values mean a longer build or larger peak. Wall-time changes use matched rounds. Memory differences are differences between medians in MiB.

| Workload | Fresh time [95%] | RSS | Edited time [95%] | RSS |
| --- | ---: | ---: | ---: | ---: |
| ClustKV | +0.19% [-1.28, +0.98] | -0.05 | -0.26% [-0.91, +1.17] | -0.02 |
| ClustMQ | -0.13% [-2.61, +1.63] | +0.00 | -0.43% [-1.62, +0.91] | +0.02 |
| ClustLog | -0.53% [-1.52, +1.62] | +0.01 | -0.68% [-1.74, +1.12] | -0.07 |
| ClustWorld | +0.54% [-0.93, +1.02] | +0.00 | +0.16% [-1.73, +2.14] | +0.04 |
| Compiler graph | -1.37% [-2.29, -0.40] | +0.02 | -0.16% [-1.76, +1.00] | -0.02 |
| Todo Backend | +0.48% [-0.71, +1.49] | -0.14 | -0.17% [-1.98, +2.13] | +0.16 |

### Checked LLVM emission

These [timings](cost.csv) stop at LLVM IR, before native optimization or linking. Each [module](cost.json) has 30 measured rounds per mode. The CPU modules contain five exports each. Units are milliseconds / MiB.

| Module | A8.2 | A8.1 | A7 | F3 | Default PURO | COLI only |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| HTTP handlers | 53.04 / 26.97 | 53.12 / 26.97 | 53.05 / 26.97 | 52.89 / 26.98 | 50.40 / 26.59 | 48.77 / 26.19 |
| Standalone Todo | 78.62 / 31.64 | 78.64 / 31.66 | 78.57 / 31.64 | 78.31 / 31.64 | 77.99 / 31.62 | 75.50 / 31.23 |
| Five kernels | 30.61 / 20.70 | 30.68 / 20.66 | 30.71 / 20.73 | 30.44 / 20.73 | 30.02 / 20.61 | 28.26 / 20.04 |
| Equivalent kernels | 31.62 / 20.78 | 31.76 / 20.79 | 31.62 / 20.77 | 31.44 / 20.80 | 30.87 / 20.68 | 29.03 / 20.17 |

### Full compiler

The [bootstrap check](bootstrap.json) measures checked emission of the compiler driver from a package of 160 sources. The same release compiler runs every selector in each of three balanced rounds. The sample is small. These times exclude building the CLI and the later Clang step used for reproduction.

| Compiler setting | Median seconds | Median peak MiB | IR bytes |
| --- | ---: | ---: | ---: |
| A8.2 | 21.262 | 2,665.69 | 219,863,240 |
| A8.1 | 21.408 | 2,682.67 | 219,863,240 |
| Default PURO | 21.139 | 2,681.69 | 219,875,452 |

The compiler rebuilt with Clang from the A8.2 output reproduced all 219,863,240 bytes of its own IR and 11 other modules. The bootstrap review retains P8 and P9. The new input differs from the module previously approved for the other patches.

## Correctness and scope

The [inventory](parity.json) covers 86 programs. The default and A8.1 retain their earlier IR, status and diagnostics. A8.2 matches A8.1 acceptance, diagnostics and IR on all of them. Independent models for sieve, edit distance, histogram and radix sort check four cases each, including a source edit.

All 241 release command tests, seven CLI and compiler-mode checks and eight framed runtime tests passed. The [fragment tests](../../../../cli/tests/commands/semantic.rs) cover input aliases, a local array used consistently in place of the parameter, live private data, changed seeds and increments, and execution of all three schedules in a native program. The selector accepts `a8` and `a8.2` and rejects extensions to either spelling. The native proof invalidation test passed with A8.2 and the compiler entry point passed type checking. The [archive verifier](verify.py) reproduces the eight CSV tables and the layout summary from the raw observations.

A8.2 covers one guarded region per function within the existing input and output contracts. A merged prefix is allowed when all paths reaching the preheader execute the same initialization and the immutable input binding dominates its use. A live private column, an ambiguous seed, different receiver or unproved update still disqualifies the candidate. A8.3 will address multiple regions. Summary reuse is a separate experiment.
