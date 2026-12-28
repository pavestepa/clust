# A8.3 · Composing disjoint computation fragments

28 December 2026 · [Current plan](../../../../docs/native-compiler-checkpoints.md#a8--independent-computation-fragments) · [Compiler contract](../../../../docs/semantic-planning.md#a83-composing-disjoint-regions) · [A8.2](../entries/README.md) · [Reproduction](../../../universality/README.md#a83-composition) · [Verifier](verify.py)

**Keep A8.3 opt-in.** The compiler can now optimize a second loop in the same function while preserving the original decision between them. The two-pass ClustWorld variant reached 9.52× A8.2 throughput. On the original 4 MiB log block, the two-pass ClustLog variant reached 1.007×. The second pass has no matching delimiters there. A controlled change to [alternating separators](#record-boundaries) yielded 1.51× and replacing all separators with semicolons yielded 2.47×. The original programs, their equivalent spelling and the checked result edits retain the A8.2 objects. The HTTP and framed executables also match.

Select A8.3 with `CLUST_SEMANTIC=a8.3`. A8.2 uses `a8.2`, A8.1 uses `a8`. Native PURO remains the default. The comparisons ran serially on one Darwin ARM64 host. CPU times are median microseconds per call, lower is better. Ratios are medians of paired per-round throughputs. Values above 1 favor A8.3. Dividing the two time medians may give a different value. The 95% intervals use 5,000 bootstrap resamples and describe variation within a single run. Runtime RSS and build RSS refer to separate processes.

## Two passes with an intervening decision

The [two-pass programs](../../../universality/compose_focus.py) return 61 if the first result is 17. Otherwise they return the first result plus three times the second. ClustWorld performs 32 updates, then starts again from the same input for 7 updates. The output includes each update count and the final reduction index. ClustLog uses a newline in the first pass and a semicolon in the second. It observes both final scan offsets. The other three workloads retain the checked `+ 1` edit as controls.

Each implementation links five separate objects into a common Rust driver with the graph first. All ten implementations and the two extra link orders passed the same 1,040-answer check before timing. The [raw observations](paired.json) record the graph address, the decision logs, 30 measured rounds per implementation, 1,500 runtime samples and 200 builds of the two changed cases. See the [complete comparison](paired.csv).

| Workload | A8.3 | A8.2 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 | A8.3 / A8.2 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.067 | 1.062 | 1.061 | 1.059 | 1.312 | 2.362 | 1.000 | 0.888 | 0.881 | 0.998× [0.993, 1.001] |
| ClustMQ | 0.544 | 0.540 | 0.545 | 0.519 | 0.581 | 11.131 | 1.748 | 0.579 | 0.455 | 0.998× [0.994, 1.003] |
| ClustLog | 252.779 | 255.359 | 630.834 | 633.217 | 630.464 | 24350.017 | 249.798 | 243.176 | 230.667 | 1.007× [1.002, 1.017] |
| ClustWorld | 10.199 | 97.331 | 256.986 | 256.957 | 257.339 | 360.942 | 220.322 | 187.651 | 187.518 | 9.518× [9.315, 9.658] |
| Compiler graph | 16.257 | 16.022 | 16.285 | 16.634 | 16.483 | 26.074 | 12.299 | 9.785 | 8.744 | 0.983× [0.959, 1.00022] |

The handwritten World kernel applies each update. Clust proves the closed form of the two recurrences independently and emits two weighted dot products. The difference measures the choice of algorithm on this input. The ARM64 comparison uses the existing handwritten algorithm with the same observable outputs. Reference implementations differ in arithmetic checking, so timed inputs keep all results in range.

### Peak runtime RSS in MiB

| Workload | A8.3 | A8.2 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.625 | 1.609 | 1.609 | 1.625 | 1.609 | 1.609 | 1.594 | 1.594 | 1.578 |
| ClustMQ | 1.625 | 1.625 | 1.625 | 1.625 | 1.609 | 1.695 | 1.625 | 1.625 | 1.609 |
| ClustLog | 5.625 | 5.625 | 5.625 | 5.625 | 5.609 | 11.906 | 5.625 | 5.625 | 5.609 |
| ClustWorld | 2.125 | 2.125 | 2.125 | 2.125 | 2.109 | 2.375 | 2.000 | 2.000 | 1.984 |
| Compiler graph | 1.734 | 1.734 | 1.734 | 1.734 | 1.734 | 1.734 | 1.734 | 1.734 | 1.703 |

### Cost of compiling the two-pass functions

Cells show median native object build time in milliseconds / peak RSS in MiB. Ten fresh builds per implementation exclude host linking. The compilation table later in this report also covers the original source and the checked edit.

| Workload | A8.3 | A8.2 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustWorld | 93.03 / 45.23 | 87.30 / 44.76 | 81.92 / 43.67 | 82.28 / 43.62 | 81.72 / 43.64 | 79.77 / 43.63 | 128.13 / 103.46 | 335.08 / 115.44 | 20.57 / 21.47 |
| ClustLog | 58.59 / 41.70 | 57.14 / 41.51 | 54.89 / 41.24 | 54.26 / 41.30 | 54.20 / 41.30 | 51.53 / 40.66 | 45.27 / 96.13 | 249.79 / 105.00 | 20.67 / 21.46 |

Adding a second fast path cost 5.73 ms and 0.48 MiB for ClustWorld and 1.45 ms and 0.19 MiB for ClustLog, by differences of unrounded medians. Object sizes grew by 720 and 192 bytes respectively. Each step below has its own median. Step medians need not sum to the median total. Object sizes include all sections.

| Workload | Mode | Emit ms | Clang ms | Object bytes |
| --- | --- | ---: | ---: | ---: |
| ClustWorld | A8.3 | 23.05 | 69.85 | 8,448 |
| ClustWorld | A8.2 | 23.25 | 64.12 | 7,728 |
| ClustLog | A8.3 | 19.70 | 38.77 | 5,656 |
| ClustLog | A8.2 | 19.66 | 37.57 | 5,464 |

With the measured World input, the extra compilation time corresponds to about 66 calls at the observed reduction in median time per call. This excludes linking. It does not predict the payoff for short inputs or frequent early returns.

### Record boundaries

The [controlled repeat](separators.json) uses the same ten executables, loop counts and payload bytes in 30 new rounds. The [generator](../../../universality/compose_records.py) varies only the 46,756 record separators in the 4 MiB fixture. An independent model recalculates both final offsets and both counts for every distribution. The last column compares A8.3 with A8.2. Times are in microseconds.

| Newlines / semicolons | A8.3 | A8.2 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 | Ratio [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 46,756 / 0 | 255.82 | 260.30 | 640.40 | 641.01 | 638.88 | 24389.89 | 256.22 | 244.46 | 235.96 | 1.004× [0.991, 1.018] |
| 23,378 / 23,378 | 353.43 | 538.30 | 708.48 | 710.46 | 714.56 | 29024.13 | 355.09 | 345.99 | 309.25 | 1.508× [1.482, 1.538] |
| 0 / 46,756 | 261.24 | 641.66 | 638.61 | 637.57 | 637.38 | 24294.08 | 255.38 | 244.43 | 239.07 | 2.466× [2.449, 2.506] |

On the original fixture the second pass sees one unterminated record and needs only a single match. With semicolons it must find record boundaries and count matching records repeatedly. The first pass is optimized under both selectors. The repeat on newlines shows no reliable change. Mixed delimiters give the second optimization enough records to improve throughput by 51%. The handwritten scan remains faster on all three distributions.

### Independent checks and isolated timing

The [differential checks](cases.json) compare nine programs against independent models. They cover two and three typed reductions, one rejected neighbor, exclusive branches, repeated record searches, weighted folds and mixed orders. Each selector checks 135 inputs per program and 17 extra lengths per typed program. Another 135 checks force two portable vector folds, bringing the total to 2,701. Enabling explanations leaves each LLVM module unchanged.

The separate in-process trial uses 24 rounds through a C driver. Each timed input is checked against the model. The typed case converts 65,538 maximal bytes to 16-bit elements before summing them. Mixed cases use the 256 KiB World fixture. The last two columns give build milliseconds / peak MiB across 12 fresh builds per mode. The driver and exported symbol differ from the comparison above.

| Passes | A8.3 µs | A8.2 µs | A8.3 / A8.2 [95%] | A8.3 build | A8.2 build |
| --- | ---: | ---: | ---: | ---: | ---: |
| World twice | 11.819 | 106.259 | 8.917× [8.789, 9.074] | 94.94 / 45.31 | 89.47 / 44.73 |
| Logs twice | 261.219 | 260.555 | 0.997× [0.993, 1.004] | 57.95 / 41.70 | 56.41 / 41.52 |
| Typed sum twice | 32.864 | 69.486 | 2.124× [2.101, 2.137] | 55.10 / 42.34 | 43.87 / 38.91 |
| Logs then World | 16.406 | 176.441 | 10.752× [10.715, 10.767] | 71.48 / 43.77 | 67.80 / 43.09 |
| World then Logs | 16.305 | 176.597 | 10.826× [10.753, 10.860] | 70.95 / 43.87 | 68.00 / 43.22 |

## Established comparisons

The [existing edit](edits.csv) adds one to all five final results. Its [raw data](edits.json) include 30 rounds, the frozen control binaries and same-path hashes for both the LLVM IR and native objects.

| Workload | A8.3 | A8.2 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 | A8.3 / A8.2 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.055 | 1.057 | 1.057 | 1.056 | 1.306 | 2.355 | 0.975 | 0.795 | 0.889 | 1.002× [0.999, 1.003] |
| ClustMQ | 0.517 | 0.516 | 0.525 | 0.514 | 0.583 | 10.548 | 1.745 | 0.558 | 0.436 | 1.00024× [0.996, 1.003] |
| ClustLog | 182.270 | 176.628 | 176.802 | 559.489 | 556.062 | 10698.124 | 178.730 | 170.706 | 154.279 | 0.99959× [0.987, 1.002] |
| ClustWorld | 5.199 | 5.215 | 5.169 | 165.218 | 165.167 | 216.805 | 144.947 | 128.658 | 129.629 | 0.99975× [0.983, 1.009] |
| Compiler graph | 19.301 | 18.516 | 18.932 | 16.062 | 16.646 | 25.966 | 12.307 | 10.388 | 8.679 | 0.963× [0.939, 0.989] |

The graph links last in the edited rotation and first in the two-pass rotation. The graph objects match across selectors. Performance still varies with placement. See the controlled repeat below.

The [primary](a8.3.csv) and [equivalent](alt-a8.3.csv) programs each pass 1,040 independent checks. The [first](a8.3.json) and [second](alt-a8.3.json) rotations cover 16,200 observations, including five additional inputs. There are 18 implementations, 54 rounds on each main input and 36 on each variation. The graph visits 2,130 vertices and 15,312 edges. The full compiler runs separately below. The CPU tables include native language baselines. All CSVs also include process peak RSS.

### Primary source

| Workload | A8.3 | A8.2 | A8.1 | A7 | PURO | Rust | C++ | ARM64 | A8.3 / A8.2 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.055 | 1.053 | 1.052 | 1.055 | 1.305 | 0.987 | 0.868 | 0.882 | 0.99983× [0.996, 1.002] |
| ClustMQ | 0.514 | 0.536 | 0.514 | 0.514 | 0.567 | 1.644 | 0.550 | 0.433 | 1.001× [1.00005, 1.002] |
| ClustLog | 178.662 | 176.839 | 178.035 | 178.273 | 558.940 | 173.925 | 171.257 | 151.505 | 0.999× [0.994, 1.001] |
| ClustWorld | 5.179 | 5.218 | 5.177 | 5.139 | 163.218 | 144.923 | 128.388 | 129.492 | 0.998× [0.992, 1.002] |
| Compiler graph | 16.254 | 16.127 | 16.096 | 16.024 | 16.108 | 12.215 | 9.995 | 9.056 | 0.986× [0.969, 1.006] |

ClustMQ had a small paired difference on the primary input (+0.129%, interval +0.005% to +0.215%). The equivalent source did not reproduce it. The graph on the edited input was 3.73% slower in this rotation. Both workloads retain the same A8.2 IR and object bytes. The optional `--linked` check confirms identical instructions in both primary and equivalent executables across selectors. The edited host differs, but the linked graph instructions and address match. This gives a control for run variation even when an individual interval excludes one. Ratios in these tables come from the A8.2 rows of the CSVs. The historical CPU runner prints its comparison with F3 to the terminal.

### Equivalent source

| Workload | A8.3 | A8.2 | A8.1 | A7 | PURO | Rust | C++ | ARM64 | A8.3 / A8.2 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.065 | 1.067 | 1.065 | 1.063 | 1.319 | 0.984 | 0.875 | 0.922 | 0.998× [0.995, 1.003] |
| ClustMQ | 0.528 | 0.536 | 0.542 | 0.536 | 1.805 | 1.704 | 0.574 | 0.453 | 0.999× [0.998, 1.003] |
| ClustLog | 186.475 | 181.790 | 181.066 | 183.712 | 561.380 | 181.710 | 172.587 | 152.223 | 0.997× [0.995, 1.00025] |
| ClustWorld | 5.356 | 5.321 | 5.427 | 5.280 | 164.443 | 147.564 | 130.993 | 130.639 | 1.002× [0.996, 1.010] |
| Compiler graph | 16.267 | 16.444 | 16.340 | 16.500 | 16.472 | 12.345 | 10.092 | 8.788 | 1.00028× [0.994, 1.017] |

### Primary runtime peak RSS in MiB

| Workload | A8.3 | A8.2 | A8.1 | A7 | PURO | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.602 | 1.609 | 1.609 | 1.609 | 1.594 | 1.578 | 1.594 | 1.578 |
| ClustMQ | 1.594 | 1.609 | 1.609 | 1.609 | 1.609 | 1.617 | 1.625 | 1.609 |
| ClustLog | 5.594 | 5.594 | 5.609 | 5.594 | 5.609 | 5.609 | 5.625 | 5.609 |
| ClustWorld | 1.969 | 1.969 | 1.984 | 1.969 | 1.984 | 1.984 | 2.000 | 1.984 |
| Compiler graph | 1.719 | 1.719 | 1.719 | 1.719 | 1.719 | 1.734 | 1.734 | 1.703 |

### Graph layout check

The [controlled repeat](layout.json) uses the two-pass source across all four executables. For each selector the [linker test](../../../universality/compose_focus.py) moves the graph from first to last while retaining the same five objects. Only the Log and World objects differ between selectors. All four executables passed the 1,040-answer check. Each placement had 48 matched rounds. The addresses below are link-time symbol addresses.

| Graph placement | A8.3 address | A8.2 address | A8.3 µs | A8.2 µs | A8.3 throughput vs A8.2 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: |
| First | `0x100040154` | `0x100040154` | 16.119 | 15.827 | -1.62% [-3.00, -0.39] |
| Last | `0x100041edc` | `0x100041bd4` | 15.892 | 16.186 | +1.07% [-0.11, +2.61] |

The paired difference changes sign with link order. Even with the graph at the same address the other code differs. The measurements do not identify a consistent graph speedup or loss attributable to A8.3. Keep both placements when reviewing future changes.

## Todo Backend

The [concurrent rotation](a8.3-http.csv) covers 3,144 samples and 555,376,640 verified responses over private socket pairs with in-memory storage. PostgreSQL and external TCP are outside this run. HTTP uses 28 rounds per case, including short CRUD from 1 to 1,024 connections. At 1,024 connections each long CRUD sample has 917,504 requests and each long GET or binary sample has 229,376. [Raw metrics](a8.3-http.json) include per-process CPU time and latency percentiles.

### HTTP at 1,024 connections

Throughput is requests per second. Latencies are per-run p99 medians in milliseconds. Peak server RSS is in MiB. PURO and A3 share an executable. The ARM64 server handles a narrower HTTP grammar. The ARM64 codec under Hyper is a separate control.

| Server | CRUD/s | p99 ms | MiB | GET/s | p99 ms | MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| A8.3 | 937,342 | 1.328 | 13.80 | 960,838 | 1.250 | 13.73 |
| A8.2 | 941,668 | 1.313 | 13.80 | 959,292 | 1.259 | 13.73 |
| A8.1 | 941,398 | 1.319 | 13.80 | 959,650 | 1.248 | 13.75 |
| A7 | 940,483 | 1.318 | 13.80 | 958,856 | 1.268 | 13.74 |
| A6 | 940,796 | 1.315 | 13.80 | 951,044 | 1.276 | 13.73 |
| F3 | 943,336 | 1.312 | 13.80 | 953,541 | 1.291 | 13.73 |
| F2 | 944,378 | 1.308 | 13.83 | 951,516 | 1.271 | 13.75 |
| F1 | 889,028 | 1.414 | 14.03 | 951,649 | 1.226 | 13.99 |
| PURO / A3 | 604,576 | 1.996 | 15.20 | 619,972 | 1.864 | 15.14 |
| COLI only | 407,740 | 2.952 | 15.23 | 415,938 | 2.648 | 15.11 |
| Rust Hyper | 427,344 | 2.834 | 28.55 | 466,786 | 2.526 | 28.47 |
| ARM64 | 845,050 | 1.404 | 7.83 | 859,812 | 1.346 | 7.83 |
| Hyper + ARM64 codec | 436,998 | 2.756 | 28.48 | 475,120 | 2.460 | 28.45 |
| Manual R12 | 938,320 | 1.302 | 13.81 | 949,512 | 1.227 | 13.77 |

| A8.3 relative to | CRUD throughput [95%] | GET throughput [95%] |
| --- | ---: | ---: |
| A8.2 | -0.29% [-0.96, +0.15] | -0.01% [-0.49, +0.31] |
| A8.1 | -0.24% [-0.77, +0.23] | +0.11% [-0.31, +0.53] |
| A7 | +0.14% [-1.08, +0.57] | +0.11% [-0.58, +0.59] |
| PURO / A3 | +53.67% [+53.05, +55.74] | +53.04% [+50.47, +55.97] |
| COLI only | +129.32% [+127.44, +131.02] | +130.71% [+127.64, +131.19] |
| Rust Hyper | +119.58% [+117.69, +121.16] | +105.46% [+103.78, +106.44] |
| ARM64 | +10.27% [+9.41, +11.10] | +11.61% [+11.08, +11.96] |
| Hyper + ARM64 codec | +113.67% [+112.18, +115.17] | +101.79% [+100.97, +103.53] |
| Manual R12 | -0.09% [-0.53, +0.53] | +0.43% [-0.08, +1.12] |

The HTTP and framed executable hashes match A8.2. Observed differences between those selectors on these services measure run variation. A comparison with default PURO also includes earlier service optimizations.

### Binary records at 1,024 connections

The framed service has ten implementations and 40 rounds. Only matching binary protocol controls enter the comparison.

| Server | Records/s | p99 ms | MiB | A8.3 relative throughput [95%] |
| --- | ---: | ---: | ---: | ---: |
| A8.3 | 1,068,704 | 1.116 | 8.45 | +0.00% [+0.00, +0.00] |
| A8.2 | 1,071,496 | 1.117 | 8.45 | -0.05% [-0.49, +0.57] |
| A8.1 | 1,067,812 | 1.134 | 8.44 | -0.24% [-0.37, +0.14] |
| A7 | 1,070,290 | 1.125 | 8.44 | +0.10% [-0.50, +0.59] |
| A6 | 1,069,673 | 1.136 | 8.44 | -0.24% [-0.49, +0.46] |
| F3 | 1,072,632 | 1.145 | 8.45 | +0.07% [-0.73, +0.53] |
| F2 | 1,054,490 | 1.138 | 8.39 | +1.35% [+0.83, +1.97] |
| F1 | 1,068,208 | 1.137 | 8.50 | -0.04% [-0.53, +0.72] |
| Queued | 783,406 | 1.695 | 9.52 | +36.19% [+35.41, +37.19] |
| Manual R12 | 1,047,764 | 1.150 | 8.42 | +1.86% [+1.18, +2.42] |

### Standalone replay

The [standalone run](replay.csv) measures routing, storage, transport and cleanup without concurrent sockets. Inputs and response digests match A8.2. The [raw observations](replay.json) cover 60 CRUD and 30 steady rounds. These process timings include startup and teardown.

| Mode | CRUD/s | CRUD MiB | Steady/s | Steady MiB |
| --- | ---: | ---: | ---: | ---: |
| A8.3 | 1,974,545 | 1.73 | 3,913,244 | 1.41 |
| A8.2 | 2,028,083 | 1.73 | 3,912,754 | 1.41 |
| A8.1 | 2,054,715 | 1.72 | 3,909,680 | 1.39 |
| A7 | 2,023,560 | 1.72 | 3,907,471 | 1.39 |
| A6 | 2,078,056 | 1.73 | 3,931,677 | 1.41 |
| A5 | 2,039,009 | 1.73 | 3,932,861 | 1.41 |
| A4 | 2,075,580 | 1.73 | 3,945,059 | 1.39 |
| F3 | 2,064,740 | 1.73 | 3,937,648 | 1.39 |
| F2 | 2,025,358 | 1.73 | 3,951,163 | 1.41 |
| F1 | 2,046,434 | 1.73 | 3,926,826 | 1.39 |
| A3 | 2,059,535 | 1.72 | 3,911,266 | 1.41 |
| PURO | 2,021,690 | 1.73 | 3,907,587 | 1.41 |
| COLI only | 1,679,369 | 1.73 | 2,758,467 | 1.39 |
| Rust Hyper | 48,601 | 4.34 | 53,617 | 3.76 |
| ARM64 | 1,655,377 | 1.61 | 3,223,644 | 1.36 |

The short CRUD rotation measured A8.3 / A8.2 at 0.979× [0.968, 0.993]. The executables for A8.3, A8.2 and F3 have identical instruction sections. In a separate [process repeat](parity.json), each of the six possible launch orders occurs 20 times. Every response was verified. The short-run drop did not reproduce. The resulting throughput ratios are 1.004× [0.993, 1.019] against A8.2 and 1.005× [0.993, 1.026] against F3.

## Compilation time and memory

macOS-26.6.2-arm64-arm-64bit · Apple clang version 21.0.0 (clang-2100.1.1.101) · rustc 1.100.0 (0ef1bc386 2026-11-09). Each cell shows median elapsed milliseconds / median peak RSS in MiB. The [native build study](builds.csv) has 1,410 [observations](builds.json). Each pair starts in a fresh directory with warm filesystem caches. Five kernels build to separate native objects. Todo includes final linking. Existing Rust dependencies and the Clust C transport are outside the timer. The paired edit adds one to the returned CPU answer or changes Todo capacity from 4,096 to 4,095. Each untimed pair checks both versions.

Clust runs checked LLVM emission and Clang. Rust uses a fresh incremental directory per pair and reuses it for the edit. The other implementations recompile. Child peaks come from `wait4`. For a multi-step build the elapsed times are summed and the largest step peak is retained. These peaks measure compiler processes separately from the running program. There are eleven pairs per implementation on each CPU kernel and ten on Todo. The suite has no C++ Todo implementation.

### Fresh build

| Workload | A8.3 | A8.2 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 46.25 / 39.09 | 47.17 / 39.12 | 46.49 / 39.14 | 46.59 / 39.11 | 47.52 / 39.34 | 47.20 / 39.41 | 42.20 / 94.08 | 270.17 / 104.98 | 22.17 / 21.44 |
| ClustMQ | 55.09 / 42.20 | 55.50 / 42.17 | 55.17 / 42.19 | 55.79 / 42.16 | 53.11 / 42.12 | 50.93 / 39.91 | 43.07 / 95.27 | 269.27 / 106.72 | 21.78 / 21.44 |
| ClustLog | 54.57 / 40.95 | 55.57 / 40.94 | 55.46 / 40.95 | 55.33 / 40.89 | 53.46 / 40.83 | 55.78 / 39.97 | 42.98 / 94.67 | 271.64 / 104.14 | 22.57 / 21.45 |
| ClustWorld | 62.15 / 42.86 | 61.31 / 42.92 | 61.07 / 42.91 | 61.67 / 42.92 | 55.07 / 41.31 | 53.55 / 41.22 | 113.30 / 102.09 | 333.90 / 116.02 | 22.28 / 21.44 |
| Compiler graph | 70.31 / 42.11 | 69.85 / 42.09 | 70.37 / 42.08 | 70.07 / 42.08 | 69.78 / 42.06 | 76.77 / 43.44 | 60.19 / 102.47 | 291.18 / 110.05 | 22.51 / 21.44 |
| Todo Backend | 354.50 / 61.07 | 355.54 / 61.04 | 349.46 / 61.11 | 350.48 / 60.98 | 348.51 / 61.12 | 333.25 / 59.34 | 527.92 / 228.90 | – | 42.34 / 34.00 |

### Build after a source edit

| Workload | A8.3 | A8.2 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 46.66 / 39.16 | 46.61 / 39.12 | 46.72 / 39.17 | 46.82 / 39.19 | 47.71 / 39.31 | 47.78 / 39.41 | 43.84 / 96.61 | 266.52 / 105.06 | 21.68 / 21.47 |
| ClustMQ | 55.87 / 42.17 | 55.28 / 42.19 | 55.77 / 42.19 | 55.28 / 42.25 | 53.71 / 42.12 | 51.03 / 39.89 | 43.68 / 97.91 | 270.14 / 106.73 | 20.76 / 21.45 |
| ClustLog | 55.58 / 40.95 | 55.55 / 40.91 | 56.02 / 40.97 | 53.73 / 40.83 | 53.53 / 40.80 | 55.78 / 39.97 | 43.38 / 93.81 | 269.81 / 104.19 | 21.82 / 21.45 |
| ClustWorld | 62.18 / 42.89 | 61.61 / 42.91 | 61.73 / 42.91 | 55.97 / 41.34 | 56.02 / 41.31 | 53.33 / 41.22 | 112.99 / 103.75 | 337.38 / 115.86 | 21.58 / 21.45 |
| Compiler graph | 70.33 / 42.09 | 70.53 / 42.09 | 70.62 / 42.16 | 69.96 / 42.11 | 69.43 / 42.09 | 76.57 / 43.58 | 60.68 / 102.78 | 292.39 / 110.11 | 20.87 / 21.45 |
| Todo Backend | 351.55 / 61.04 | 353.85 / 61.03 | 348.38 / 60.98 | 352.62 / 61.14 | 351.21 / 60.98 | 331.39 / 59.28 | 211.98 / 141.88 | – | 42.55 / 33.98 |

### Build cost of A8.3 relative to A8.2

Positive values mean a longer build or larger peak. Wall-time changes use matched rounds. Memory differences are differences between medians in MiB.

| Workload | Fresh time [95%] | RSS | Edited time [95%] | RSS |
| --- | ---: | ---: | ---: | ---: |
| ClustKV | -1.50% [-1.88, -1.10] | -0.03 | +0.73% [-0.42, +1.47] | +0.03 |
| ClustMQ | -1.09% [-2.72, +1.05] | +0.03 | +0.77% [-0.68, +2.63] | -0.02 |
| ClustLog | -1.48% [-3.89, +2.78] | +0.02 | +0.05% [-1.80, +2.34] | +0.05 |
| ClustWorld | +0.07% [-1.06, +2.72] | -0.06 | +1.11% [-1.11, +2.16] | -0.02 |
| Compiler graph | +0.66% [-1.43, +1.78] | +0.02 | -0.38% [-1.84, +1.87] | +0.00 |
| Todo Backend | +0.50% [-1.46, +5.04] | +0.03 | -0.26% [-0.97, +0.31] | +0.01 |

### Checked LLVM emission

These [timings](cost.csv) stop at LLVM IR, before native optimization or linking. Each [module](cost.json) has 33 measured rounds per mode. The CPU modules contain five exports each. Units are milliseconds / MiB.

| Module | A8.3 | A8.2 | A8.1 | A7 | F3 | Default PURO | COLI only |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| HTTP handlers | 55.46 / 26.83 | 55.46 / 26.83 | 55.34 / 26.81 | 55.48 / 26.81 | 55.20 / 26.83 | 52.89 / 26.45 | 50.83 / 26.02 |
| Standalone Todo | 81.99 / 31.50 | 81.94 / 31.45 | 81.76 / 31.47 | 81.69 / 31.48 | 81.73 / 31.47 | 81.65 / 31.44 | 78.98 / 31.00 |
| Five kernels | 32.94 / 20.48 | 32.97 / 20.48 | 32.88 / 20.48 | 32.96 / 20.48 | 32.64 / 20.48 | 32.16 / 20.34 | 30.33 / 19.75 |
| Equivalent kernels | 34.58 / 20.55 | 34.31 / 20.55 | 34.30 / 20.53 | 34.31 / 20.53 | 34.06 / 20.53 | 33.57 / 20.42 | 31.30 / 19.97 |

### Full compiler

The [bootstrap check](bootstrap.json) measures checked emission of the compiler driver from a package of 160 sources. The same release compiler runs every selector in each of three balanced rounds. The sample is small. These times exclude building the CLI and the later Clang step used for reproduction.

| Compiler setting | Median seconds | Median peak MiB | IR bytes |
| --- | ---: | ---: | ---: |
| A8.3 | 22.148 | 2,695.14 | 220,086,759 |
| A8.2 | 22.181 | 2,694.86 | 220,086,759 |
| Default PURO | 22.092 | 2,689.53 | 220,098,971 |

The compiler rebuilt with Clang from the A8.3 output reproduced all 220,086,759 bytes of its own IR and 14 other modules. A8.3 and A8.2 emitted identical IR. The bootstrap review retains P8 and P9. The compiler source changed since the last approval for the rounded P8, P10 and P11 patches, so those remain disabled.

## Correctness and scope

The [inventory](parity.json) covers 86 programs. The default and A8.2 retain their earlier IR, status and diagnostics. A8.3 matches A8.2 acceptance, diagnostics and IR on all of them. Independent models for sieve, edit distance, histogram and radix sort check four cases each, including a source edit.

All 245 release command tests, seven CLI and compiler-mode checks and eight framed runtime tests passed. The [fragment tests](../../../../cli/tests/commands/semantic.rs) execute repeated sums, bind different widths in nested fields, verify early returns and reject unsupported neighbors. A resource between two scans prints its marker exactly once after both normal completion and a forced assertion failure. The [native validation test](../../../../compiler/src/probes/validation_test.cl) checks that rejection of a partial overlap cannot reserve an unrelated block. The compiler entry point passed type checking. The [archive verifier](verify.py) reconstructs the source variants and regenerates all eight CSVs, the graph placement summary and the three record comparisons.

A8.3 accepts multiple individually proved candidates within the A8.2 input, output and graph limits. It retains the original continuation, checked operations and cleanup after each candidate. The existing family order determines priority when regions conflict. A whole-function match stays exclusive. Reuse across edits and the cost of code growth remain open for A8.4.
