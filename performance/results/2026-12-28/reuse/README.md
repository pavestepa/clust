# A8.4 · Reuse across edits and the cost of additional code

28 December 2026 · [Current plan](../../../../docs/native-compiler-checkpoints.md#a8--independent-computation-fragments) · [Compiler contract](../../../../docs/semantic-planning.md#a84-reusing-conditional-summaries-and-pricing-code-growth) · [A8.3](../composition/README.md) · [Reproduction](../../../universality/README.md#a84-reuse-and-cost) · [Verifier](verify.py)

**Keep A8.4 opt-in.** On six repeated sums, sharing a typed reduction reduced the native object from 6,968 to 3,664 bytes (47.4% smaller). Throughput on 65,538 bytes reached 1.73× A8.3. The five established workloads and both Todo services generated the same objects as A8.3. No general application speedup follows from the reduction test.

Editing one of the five kernels preserves four LIRA summaries. On these edits the median of the five paired emission-time ratios was 1.012× uncached A8.4. The cache pays to fingerprint the rebuilt graphs and their dependencies. The observed overhead outweighs the saved discovery work on these edits. The median of the five unmodified repeat ratios was 1.000×. Keep caching disabled by default. See [reuse across edits](#reuse-across-edits) for all seven cases.

Select A8.4 with `CLUST_SEMANTIC=a8.4`. Set `CLUST_SEMANTIC_CACHE` to an existing directory to enable reuse. Ordinary comparisons leave it unset. Native PURO remains the default. Tests ran serially on one Darwin ARM64 host. CPU times are median microseconds per call. Throughput ratios use matched rounds, with ratios above one favoring A8.4. Build-time ratios favor smaller values. Intervals use 5,000 bootstrap resamples and describe variation within a single run. Runtime RSS and build RSS refer to separate processes.

## Repeated reductions

The [program generator](../../../universality/reuse_checks.py) adds typed sums to the [two-pass example](../../../universality/composition.cl) and preserves its early return. A8.4 compares the cost of repeating an inline body to an estimated 1,792-byte budget beyond the first schedule. Four through six sums share one LLVM function. Every call keeps its checked fallback and output stores. The two shorter programs retain identical IR across selectors.

The [measurements](growth.json) include 152 inputs per version of each program, 1,520 checks in all. Every table row uses 24 paired rounds per input length, with 8,192 calls on short inputs and 32 calls on long inputs per round. Each call converts the bytes to 16-bit elements and computes all sums. The object sizes include all sections. Estimates refer only to extra schedules beyond the first.

| Loops | Estimate B | A8.4 object B | A8.3 object B | 33 bytes [95%] | 65,538 bytes [95%] |
| --- | ---: | ---: | ---: | ---: | ---: |
| 2 | 704 | 3,736 | 3,736 | 0.906× [0.893, 0.914] | 1.004× [0.991, 1.010] |
| 3 | 1408 | 4,544 | 4,544 | 1.073× [1.056, 1.082] | 0.998× [0.994, 1.002] |
| 4 | 192 | 3,400 | 5,360 | 1.077× [1.059, 1.106] | 1.410× [1.397, 1.417] |
| 5 | 256 | 3,520 | 6,152 | 1.009× [0.995, 1.026] | 1.523× [1.498, 1.532] |
| 6 | 320 | 3,664 | 6,968 | 0.995× [0.985, 1.013] | 1.727× [1.720, 1.735] |

**Why the long case improves.** For six sums, Clust emits six guarded calls to the same read-only reduction. The measured ARM64 library contains one call to that function. LLVM can reuse the result because the input stays unchanged. The four- and five-sum libraries also have one call each. This experiment measures the benefit of repeating the same calculation. Distinct fields require different bodies, and an intervening write can prevent reuse. The [linked check](verify.py) counts calls in the input IR and in the optimized libraries.

The two- and three-sum controls have identical linked instructions across selectors. Their 33-byte timings still differ by up to 9.4%. This variation between library instances limits what the short-input intervals can tell us about code changes. The six-sum case on 33 bytes shows no reliable gain.

The build columns give the median of twelve fresh object builds per mode in milliseconds / peak MiB. The runtime columns give nanoseconds for the short input and microseconds for the long input.

| Loops | A8.4 short ns | A8.3 short ns | A8.4 long µs | A8.3 long µs | A8.4 build | A8.3 build |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 2 | 190.65 | 177.40 | 28.48 | 28.58 | 54.38 / 42.38 | 53.88 / 42.33 |
| 3 | 169.17 | 180.56 | 29.65 | 29.68 | 59.44 / 43.14 | 59.48 / 43.13 |
| 4 | 182.03 | 197.40 | 24.13 | 34.14 | 52.40 / 41.40 | 64.57 / 44.06 |
| 5 | 171.60 | 173.31 | 25.12 | 38.36 | 54.04 / 41.60 | 70.11 / 44.88 |
| 6 | 187.62 | 186.87 | 22.99 | 39.71 | 55.51 / 41.77 | 74.99 / 45.59 |

An earlier [pilot](pilot.json) stopped adding schedules once the budget was exhausted. It optimized 4 of six sums, produced a 5,352-byte object and reached 0.554× [0.552, 0.555] A8.3 throughput on long inputs. This regression motivated sharing identical bodies. The pilot has separate compiler and driver hashes. Its raw timings document a rejected design and are excluded from all current comparisons.

## Reuse across edits

The [edit driver](../../../universality/reuse_edits.py) rotates five settings over 20 measured rounds in a single source directory. A8.3 and A8.4 perform normal checked LLVM emission. Empty starts A8.4 with no snapshot. Edited restores the snapshot from before the change. Repeat starts with the updated snapshot. Restoration happens outside the timer. These are separate compiler invocations. Each measures the entire command including cache reads and publication, stopping before Clang.

Each kernel row edits only one result in the module with five exports. Todo changes a capacity from 4,096 to 4,095. Caller adds one after the call to the six-sum function. Each cell gives median elapsed milliseconds / median peak MiB. Hits and misses count eligible functions during the first emission after the edit. The last column compares its elapsed time with uncached A8.4. A number above one means slower compilation.

| Edit | Hit / miss | A8.3 | A8.4 | Empty | Edited | Repeat | Edited time [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 4 / 1 | 33.96 / 20.16 | 33.91 / 20.14 | 34.29 / 20.17 | 34.33 / 20.23 | 34.12 / 20.14 | 1.012× [1.007, 1.020] |
| ClustMQ | 4 / 1 | 34.01 / 20.14 | 34.11 / 20.09 | 34.75 / 20.12 | 34.21 / 20.18 | 33.94 / 20.16 | 1.012× [1.007, 1.015] |
| ClustLog | 4 / 1 | 34.06 / 20.17 | 34.20 / 20.14 | 34.70 / 20.15 | 34.40 / 20.17 | 34.08 / 20.16 | 1.010× [0.999, 1.014] |
| ClustWorld | 4 / 1 | 34.43 / 20.08 | 34.12 / 20.09 | 34.96 / 20.08 | 34.62 / 20.11 | 33.99 / 20.08 | 1.016× [1.011, 1.020] |
| Compiler graph | 4 / 1 | 34.01 / 20.12 | 34.24 / 20.09 | 34.48 / 20.12 | 34.54 / 20.20 | 34.16 / 20.08 | 1.009× [1.003, 1.014] |
| Todo Backend | 0 / 0 | 84.87 / 31.30 | 84.99 / 31.13 | 85.31 / 31.10 | 85.16 / 31.11 | 85.34 / 31.11 | 1.004× [0.997, 1.013] |
| Caller | 1 / 1 | 19.76 / 14.05 | 19.71 / 13.95 | 19.95 / 14.01 | 19.92 / 14.00 | 19.89 / 14.00 | 1.016× [1.008, 1.024] |

All 700 [measured emissions](cache.json) match their respective reference hashes. On every edit the cached and uncached A8.4 paths emit byte-identical LLVM. Todo has no eligible summary in this test. The changed caller preserves the six-sum proposal and SEAL verifies the six fragments again. The cache holds only conditional family masks. The compiler recomputes helper forwarding, ownership, legality, layout and the final schedules.

Eight additional changes exercise the key. A caller-only edit preserves the callee. A changed branch, element type, exported symbol, helper effect, target capability, PURO trial policy or stride causes rediscovery. A second emission hits the new entry. The changed helper precludes both record optimizations. Changing one stride leaves one legal typed sum. Each edited and repeated emission matches a separate uncached compiler run.

## Two passes with an intervening decision

The [two-pass programs](../../../universality/compose_focus.py) return 61 if the first result is 17. Otherwise they return the first result plus three times the second. ClustWorld performs 32 updates, then starts again from the same input for 7 updates. The output includes each update count and the final reduction index. ClustLog uses a newline in the first pass and a semicolon in the second. It observes both final scan offsets. The other three workloads retain the checked `+ 1` edit as controls.

Each implementation links five separate objects into a common Rust driver with the graph first. All eleven implementations and the two extra link orders passed the same 1,040-answer check before timing. The [raw observations](paired.json) record the graph address, the decision logs, 33 measured rounds per implementation, 1,815 runtime samples and 242 builds of the two changed cases. See the [complete comparison](paired.csv).

| Workload | A8.4 | A8.3 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 | A8.4 / A8.3 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.077 | 1.073 | 1.077 | 1.076 | 1.326 | 2.391 | 0.987 | 0.871 | 0.875 | 0.999× [0.996, 1.002] |
| ClustMQ | 0.534 | 0.541 | 0.537 | 0.532 | 0.589 | 10.903 | 1.751 | 0.584 | 0.457 | 0.99989× [0.991, 1.016] |
| ClustLog | 260.500 | 259.440 | 643.212 | 642.660 | 645.422 | 24563.557 | 259.824 | 244.595 | 235.456 | 1.010× [0.989, 1.016] |
| ClustWorld | 10.519 | 10.648 | 262.410 | 262.049 | 260.966 | 367.633 | 224.803 | 191.182 | 190.473 | 0.999× [0.987, 1.024] |
| Compiler graph | 16.770 | 16.714 | 16.715 | 16.230 | 16.389 | 26.457 | 12.504 | 9.996 | 8.991 | 1.002× [0.974, 1.021] |

The handwritten World kernel applies each update. Clust proves the closed form of the two recurrences independently and emits two weighted dot products. The difference measures the choice of algorithm on this input. The ARM64 comparison uses the existing handwritten algorithm with the same observable outputs. Reference implementations differ in arithmetic checking, so timed inputs keep all results in range.

### Peak runtime RSS in MiB

| Workload | A8.4 | A8.3 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.625 | 1.625 | 1.625 | 1.625 | 1.609 | 1.625 | 1.594 | 1.594 | 1.578 |
| ClustMQ | 1.609 | 1.625 | 1.625 | 1.625 | 1.609 | 1.703 | 1.625 | 1.625 | 1.609 |
| ClustLog | 5.609 | 5.625 | 5.625 | 5.625 | 5.609 | 11.891 | 5.625 | 5.625 | 5.609 |
| ClustWorld | 2.109 | 2.125 | 2.125 | 2.125 | 2.109 | 2.531 | 2.000 | 2.000 | 1.984 |
| Compiler graph | 1.734 | 1.734 | 1.734 | 1.734 | 1.719 | 1.734 | 1.734 | 1.734 | 1.703 |

### Cost of compiling the two-pass functions

Cells show median native object build time in milliseconds / peak RSS in MiB. Eleven fresh builds per implementation exclude host linking. The compilation table later in this report also covers the original source and the checked edit.

| Workload | A8.4 | A8.3 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustWorld | 99.76 / 45.31 | 100.06 / 45.31 | 88.89 / 43.61 | 88.37 / 43.66 | 87.84 / 43.64 | 86.04 / 43.67 | 135.55 / 103.47 | 360.08 / 115.48 | 23.06 / 21.44 |
| ClustLog | 61.76 / 41.67 | 61.98 / 41.67 | 56.96 / 41.20 | 57.65 / 41.28 | 57.34 / 41.30 | 55.32 / 40.70 | 47.21 / 96.62 | 266.92 / 105.05 | 22.93 / 21.47 |

Both selectors emit identical objects on these two programs. Each step below has its own median. Step medians need not sum to the median total. Object sizes include all sections.

| Workload | Mode | Emit ms | Clang ms | Object bytes |
| --- | --- | ---: | ---: | ---: |
| ClustWorld | A8.4 | 24.72 | 75.04 | 8,440 |
| ClustWorld | A8.3 | 24.99 | 74.86 | 8,440 |
| ClustLog | A8.4 | 20.43 | 41.31 | 5,648 |
| ClustLog | A8.3 | 20.61 | 41.47 | 5,648 |

### Record boundaries

The [controlled repeat](separators.json) uses the same eleven executables, loop counts and payload bytes in 33 new rounds. The [generator](../../../universality/compose_records.py) varies only the 46,756 record separators in the 4 MiB fixture. An independent model recalculates both final offsets and both counts for every distribution. The last column compares A8.4 with A8.3. Times are in microseconds.

| Newlines / semicolons | A8.4 | A8.3 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 | Ratio [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 46,756 / 0 | 251.43 | 253.43 | 630.44 | 630.23 | 634.62 | 24096.36 | 249.92 | 241.25 | 229.50 | 1.002× [0.979, 1.017] |
| 23,378 / 23,378 | 353.52 | 350.35 | 708.80 | 709.10 | 715.71 | 28567.97 | 361.26 | 337.80 | 296.92 | 0.995× [0.975, 1.020] |
| 0 / 46,756 | 254.19 | 251.62 | 625.90 | 625.89 | 627.08 | 24175.49 | 245.89 | 239.25 | 233.12 | 1.003× [0.992, 1.010] |

On the original fixture the second pass sees one unterminated record and needs only a single match. With semicolons it must find record boundaries and count matching records repeatedly. Both passes have the same schedules under A8.3 and A8.4.

### Independent checks and isolated timing

The [differential checks](cases.json) compare nine programs against independent models. They cover two and three typed reductions, one rejected neighbor, exclusive branches, repeated record searches, weighted folds and mixed orders. Each selector checks 135 inputs per program and 17 extra lengths per typed program. Another 135 checks force two portable vector folds, bringing the total to 2,701. Enabling explanations leaves each LLVM module unchanged.

The separate in-process trial uses 24 rounds through a C driver. Each timed input is checked against the model. The typed case converts 65,538 maximal bytes to 16-bit elements before summing them. Mixed cases use the 256 KiB World fixture. The last two columns give build milliseconds / peak MiB across 12 fresh builds per mode. The driver and exported symbol differ from the comparison above.

| Passes | A8.4 µs | A8.3 µs | A8.4 / A8.3 [95%] | A8.4 build | A8.3 build |
| --- | ---: | ---: | ---: | ---: | ---: |
| World twice | 11.527 | 11.376 | 0.998× [0.990, 1.00042] | 98.01 / 45.30 | 98.02 / 45.26 |
| Logs twice | 261.829 | 266.737 | 1.014× [0.998, 1.026] | 60.75 / 41.68 | 60.62 / 41.69 |
| Typed sum twice | 35.743 | 35.749 | 0.997× [0.968, 1.005] | 54.10 / 42.37 | 53.52 / 42.32 |
| Logs then World | 20.333 | 20.433 | 1.00001× [0.996, 1.004] | 73.11 / 43.74 | 73.49 / 43.78 |
| World then Logs | 20.678 | 20.648 | 0.997× [0.990, 1.00029] | 75.00 / 43.88 | 74.57 / 43.89 |

## Established comparisons

The [existing edit](edits.csv) adds one to all five final results. Its [raw data](edits.json) include 33 rounds, the frozen control binaries and same-path hashes for both the LLVM IR and native objects.

| Workload | A8.4 | A8.3 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 | A8.4 / A8.3 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.075 | 1.074 | 1.071 | 1.073 | 1.326 | 2.383 | 0.968 | 0.792 | 0.915 | 0.997× [0.994, 1.001] |
| ClustMQ | 0.541 | 0.543 | 0.545 | 0.542 | 0.610 | 10.675 | 1.786 | 0.585 | 0.454 | 1.010× [0.985, 1.018] |
| ClustLog | 188.779 | 188.488 | 185.966 | 566.346 | 565.279 | 10901.305 | 181.619 | 175.639 | 155.888 | 0.996× [0.975, 1.010] |
| ClustWorld | 5.368 | 5.338 | 5.344 | 167.747 | 167.427 | 219.869 | 147.170 | 130.613 | 131.480 | 0.999× [0.971, 1.014] |
| Compiler graph | 19.021 | 18.754 | 18.431 | 16.530 | 16.620 | 26.375 | 12.508 | 10.612 | 9.006 | 0.985× [0.945, 1.002] |

The graph links last in the edited rotation and first in the two-pass rotation. The graph objects match across selectors. Performance still varies with placement. See the controlled repeat below.

The [primary](a8.4.csv) and [equivalent](alt-a8.4.csv) programs each pass 1,040 independent checks. The [first](a8.4.json) and [second](alt-a8.4.json) rotations cover 18,050 observations, including five additional inputs. There are 19 implementations, 57 rounds on each main input and 38 on each variation. The graph visits 2,130 vertices and 15,312 edges. The full compiler runs separately below. The CPU tables include native language baselines. All CSVs also include process peak RSS.

### Primary source

| Workload | A8.4 | A8.3 | A8.1 | A7 | PURO | Rust | C++ | ARM64 | A8.4 / A8.3 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.070 | 1.068 | 1.071 | 1.067 | 1.325 | 0.986 | 0.878 | 0.889 | 0.999× [0.997, 1.001] |
| ClustMQ | 0.534 | 0.526 | 0.531 | 0.535 | 0.601 | 1.721 | 0.571 | 0.446 | 0.997× [0.992, 1.001] |
| ClustLog | 183.792 | 183.839 | 183.803 | 184.823 | 565.303 | 179.253 | 173.242 | 151.921 | 1.004× [0.989, 1.012] |
| ClustWorld | 5.257 | 5.348 | 5.365 | 5.347 | 165.935 | 147.227 | 130.329 | 131.131 | 1.010× [0.999, 1.027] |
| Compiler graph | 16.543 | 16.246 | 16.408 | 16.643 | 16.542 | 12.389 | 10.250 | 8.868 | 0.990× [0.971, 1.002] |

### Equivalent source

| Workload | A8.4 | A8.3 | A8.1 | A7 | PURO | Rust | C++ | ARM64 | A8.4 / A8.3 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.070 | 1.071 | 1.070 | 1.069 | 1.326 | 0.979 | 0.888 | 0.913 | 0.999× [0.996, 1.003] |
| ClustMQ | 0.546 | 0.543 | 0.546 | 0.539 | 1.796 | 1.739 | 0.583 | 0.455 | 1.002× [0.988, 1.008] |
| ClustLog | 187.535 | 186.538 | 183.727 | 185.770 | 569.438 | 183.160 | 176.232 | 154.587 | 0.989× [0.977, 1.00024] |
| ClustWorld | 5.393 | 5.318 | 5.342 | 5.349 | 165.394 | 147.286 | 130.562 | 131.375 | 0.996× [0.988, 1.005] |
| Compiler graph | 16.682 | 16.665 | 16.568 | 16.809 | 16.855 | 12.401 | 10.231 | 9.037 | 1.001× [0.989, 1.010] |

### Primary runtime peak RSS in MiB

| Workload | A8.4 | A8.3 | A8.1 | A7 | PURO | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.594 | 1.609 | 1.609 | 1.609 | 1.594 | 1.578 | 1.594 | 1.578 |
| ClustMQ | 1.609 | 1.594 | 1.609 | 1.609 | 1.609 | 1.625 | 1.625 | 1.609 |
| ClustLog | 5.609 | 5.594 | 5.609 | 5.594 | 5.609 | 5.609 | 5.625 | 5.609 |
| ClustWorld | 1.984 | 1.969 | 1.984 | 1.969 | 1.984 | 1.984 | 2.000 | 1.984 |
| Compiler graph | 1.719 | 1.703 | 1.719 | 1.719 | 1.719 | 1.734 | 1.734 | 1.703 |

### Graph layout check

The [controlled repeat](layout.json) uses the two-pass source across all four executables. For each selector the [linker test](../../../universality/compose_focus.py) moves the graph from first to last while retaining the same five objects. All five objects match between selectors. All four executables passed the 1,040-answer check. Each placement had 48 matched rounds. The addresses below are link-time symbol addresses.

| Graph placement | A8.4 address | A8.3 address | A8.4 µs | A8.3 µs | A8.4 throughput vs A8.3 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: |
| First | `0x100040154` | `0x100040154` | 15.997 | 15.992 | -0.13% [-1.16, +1.45] |
| Last | `0x100041edc` | `0x100041edc` | 15.784 | 15.961 | +1.18% [-0.57, +2.11] |

The graph itself has the same implementation under both selectors. The paired results quantify variation for each link order. They do not establish an algorithmic graph improvement.

## Todo Backend

The [concurrent rotation](a8.4-http.csv) covers 3,634 samples and 643,241,984 verified responses over private socket pairs with in-memory storage. PostgreSQL and external TCP are outside this run. HTTP uses 30 rounds per case, including short CRUD from 1 to 1,024 connections. At 1,024 connections each long CRUD sample has 917,504 requests and each long GET or binary sample has 229,376. [Raw metrics](a8.4-http.json) include per-process CPU time and latency percentiles.

### HTTP at 1,024 connections

Throughput is requests per second. Latencies are per-run p99 medians in milliseconds. Peak server RSS is in MiB. PURO and A3 share an executable. The ARM64 server handles a narrower HTTP grammar. The ARM64 codec under Hyper is a separate control.

| Server | CRUD/s | p99 ms | MiB | GET/s | p99 ms | MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| A8.4 | 995,192 | 1.067 | 13.80 | 989,438 | 1.057 | 13.73 |
| A8.3 | 996,190 | 1.066 | 13.80 | 990,096 | 1.057 | 13.73 |
| A8.2 | 994,615 | 1.071 | 13.81 | 988,752 | 1.064 | 13.73 |
| A8.1 | 997,338 | 1.062 | 13.80 | 987,876 | 1.058 | 13.75 |
| A7 | 995,566 | 1.065 | 13.80 | 992,066 | 1.061 | 13.73 |
| A6 | 992,681 | 1.066 | 13.80 | 991,816 | 1.056 | 13.75 |
| F3 | 994,080 | 1.067 | 13.80 | 990,614 | 1.059 | 13.73 |
| F2 | 989,228 | 1.076 | 13.83 | 991,561 | 1.056 | 13.75 |
| F1 | 904,019 | 1.310 | 14.03 | 977,894 | 1.066 | 13.97 |
| PURO / A3 | 627,542 | 1.857 | 15.19 | 631,484 | 1.691 | 15.15 |
| COLI only | 415,971 | 2.763 | 15.22 | 424,873 | 2.487 | 15.07 |
| Rust Hyper | 448,213 | 2.510 | 28.54 | 488,718 | 2.178 | 28.47 |
| ARM64 | 883,292 | 1.189 | 7.83 | 876,170 | 1.191 | 7.83 |
| Hyper + ARM64 codec | 461,042 | 2.430 | 28.50 | 496,305 | 2.122 | 28.45 |
| Manual R12 | 965,086 | 1.160 | 13.80 | 971,559 | 1.079 | 13.75 |

| A8.4 relative to | CRUD throughput [95%] | GET throughput [95%] |
| --- | ---: | ---: |
| A8.3 | -0.15% [-0.39, +0.34] | -0.03% [-0.60, +0.31] |
| A8.1 | -0.14% [-0.58, +0.20] | +0.38% [-0.57, +0.73] |
| A7 | -0.08% [-0.43, +0.39] | -0.03% [-0.72, +0.45] |
| PURO / A3 | +57.80% [+56.81, +58.83] | +56.25% [+54.95, +57.18] |
| COLI only | +138.26% [+135.27, +139.95] | +132.39% [+131.56, +134.54] |
| Rust Hyper | +121.69% [+120.62, +122.33] | +103.33% [+101.99, +105.05] |
| ARM64 | +12.48% [+11.90, +12.78] | +12.77% [+12.43, +13.01] |
| Hyper + ARM64 codec | +116.16% [+115.22, +116.32] | +99.76% [+98.64, +100.62] |
| Manual R12 | +3.07% [+2.26, +3.40] | +2.02% [+1.46, +2.53] |

The HTTP and framed executable hashes match A8.3. Observed differences between those selectors on these services measure run variation. A comparison with default PURO also includes earlier service optimizations.

### Binary records at 1,024 connections

The framed service has eleven implementations and 44 rounds. Only matching binary protocol controls enter the comparison.

| Server | Records/s | p99 ms | MiB | A8.4 relative throughput [95%] |
| --- | ---: | ---: | ---: | ---: |
| A8.4 | 1,096,006 | 1.072 | 8.44 | +0.00% [+0.00, +0.00] |
| A8.3 | 1,098,796 | 1.094 | 8.45 | -0.01% [-0.46, +0.33] |
| A8.2 | 1,101,716 | 0.970 | 8.45 | -0.56% [-0.94, -0.05] |
| A8.1 | 1,105,589 | 0.955 | 8.45 | -0.29% [-0.59, +0.14] |
| A7 | 1,100,982 | 0.993 | 8.45 | -0.26% [-0.64, +0.25] |
| A6 | 1,103,845 | 0.991 | 8.45 | -0.15% [-0.75, +0.22] |
| F3 | 1,103,270 | 0.980 | 8.45 | -0.34% [-0.76, -0.05] |
| F2 | 1,085,556 | 1.042 | 8.39 | +1.27% [+0.77, +1.65] |
| F1 | 1,106,296 | 0.998 | 8.52 | -0.27% [-0.51, +0.11] |
| Queued | 791,812 | 1.605 | 9.53 | +37.75% [+36.18, +38.64] |
| Manual R12 | 1,083,204 | 0.988 | 8.41 | +1.68% [+1.27, +2.18] |

### Standalone replay

The [standalone run](replay.csv) measures routing, storage, transport and cleanup without concurrent sockets. Inputs and response digests match A8.3. The [raw observations](replay.json) cover 64 CRUD and 32 steady rounds. These process timings include startup and teardown.

| Mode | CRUD/s | CRUD MiB | Steady/s | Steady MiB |
| --- | ---: | ---: | ---: | ---: |
| A8.4 | 2,103,977 | 1.73 | 4,046,057 | 1.39 |
| A8.3 | 2,145,986 | 1.73 | 4,044,848 | 1.41 |
| A8.2 | 2,146,334 | 1.73 | 4,058,359 | 1.41 |
| A8.1 | 2,158,183 | 1.72 | 4,059,099 | 1.39 |
| A7 | 2,163,901 | 1.72 | 4,071,157 | 1.39 |
| A6 | 2,150,203 | 1.73 | 4,074,741 | 1.41 |
| A5 | 2,139,596 | 1.73 | 4,078,894 | 1.41 |
| A4 | 2,166,381 | 1.73 | 4,056,848 | 1.39 |
| F3 | 2,137,048 | 1.73 | 4,049,431 | 1.39 |
| F2 | 2,162,363 | 1.73 | 4,069,346 | 1.41 |
| F1 | 2,150,579 | 1.73 | 4,080,578 | 1.39 |
| A3 | 2,150,093 | 1.72 | 4,062,032 | 1.41 |
| PURO | 2,172,367 | 1.73 | 4,052,561 | 1.41 |
| COLI only | 1,749,231 | 1.73 | 2,823,683 | 1.39 |
| Rust Hyper | 49,135 | 4.34 | 54,135 | 3.75 |
| ARM64 | 1,741,598 | 1.61 | 3,341,957 | 1.36 |

The short CRUD rotation measured A8.4 / A8.3 at 0.978× [0.969, 1.003]. The executables for A8.4, A8.3 and F3 have identical instruction sections. In a separate [process repeat](parity.json), each of the six possible launch orders occurs 20 times. Every response was verified. The resulting throughput ratios are 0.998× [0.984, 1.008] against A8.3 and 0.995× [0.983, 1.006] against F3.

## Compilation time and memory

macOS-26.6.2-arm64-arm-64bit · Apple clang version 21.0.0 (clang-2100.1.1.101) · rustc 1.100.0 (0ef1bc386 2026-11-09). Each cell shows median elapsed milliseconds / median peak RSS in MiB. The [native build study](builds.csv) has 1,682 [observations](builds.json). Each pair starts in a fresh directory with warm filesystem caches. Five kernels build to separate native objects. Todo includes final linking. Existing Rust dependencies and the Clust C transport are outside the timer. The paired edit adds one to the returned CPU answer or changes Todo capacity from 4,096 to 4,095. Each untimed pair checks both versions.

Clust runs checked LLVM emission and Clang. Rust uses a fresh incremental directory per pair and reuses it for the edit. The other implementations recompile. Child peaks come from `wait4`. For a multi-step build the elapsed times are summed and the largest step peak is retained. These peaks measure compiler processes separately from the running program. There are twelve pairs per implementation on each CPU kernel and eleven on Todo. The suite has no C++ Todo implementation.

### Fresh build

| Workload | A8.4 | A8.3 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 45.56 / 39.12 | 45.43 / 39.15 | 45.44 / 39.13 | 45.60 / 39.14 | 46.45 / 39.33 | 45.73 / 39.41 | 41.53 / 94.03 | 253.59 / 104.96 | 21.90 / 21.47 |
| ClustMQ | 55.33 / 42.18 | 55.17 / 42.14 | 55.08 / 42.15 | 55.42 / 42.20 | 53.10 / 42.10 | 50.52 / 39.88 | 43.13 / 95.28 | 265.87 / 106.78 | 21.62 / 21.45 |
| ClustLog | 52.51 / 40.97 | 52.78 / 40.92 | 52.82 / 40.91 | 52.70 / 40.95 | 50.78 / 40.80 | 52.53 / 39.95 | 40.81 / 94.43 | 251.96 / 104.06 | 22.04 / 21.45 |
| ClustWorld | 60.08 / 42.86 | 60.13 / 42.87 | 60.53 / 42.86 | 60.09 / 42.90 | 54.46 / 41.30 | 51.87 / 41.20 | 110.75 / 102.08 | 319.76 / 116.04 | 22.09 / 21.45 |
| Compiler graph | 68.45 / 42.07 | 68.81 / 42.08 | 68.62 / 42.09 | 68.31 / 42.08 | 68.01 / 42.08 | 75.37 / 43.52 | 59.82 / 102.48 | 284.46 / 110.05 | 22.36 / 21.46 |
| Todo Backend | 355.04 / 61.14 | 351.70 / 61.08 | 351.23 / 61.09 | 355.64 / 61.08 | 353.64 / 61.06 | 331.87 / 59.31 | 528.18 / 229.98 | – | 43.14 / 33.98 |

### Build after a source edit

| Workload | A8.4 | A8.3 | A8.1 | A7 | PURO | COLI only | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 45.63 / 39.15 | 45.57 / 39.16 | 45.86 / 39.16 | 45.79 / 39.14 | 46.46 / 39.35 | 46.17 / 39.42 | 42.39 / 96.48 | 251.51 / 105.03 | 21.28 / 21.44 |
| ClustMQ | 55.28 / 42.17 | 55.49 / 42.19 | 55.19 / 42.22 | 55.02 / 42.23 | 53.64 / 42.10 | 50.94 / 39.88 | 43.87 / 97.88 | 263.12 / 106.70 | 21.59 / 21.45 |
| ClustLog | 53.38 / 40.94 | 52.86 / 40.96 | 53.35 / 40.92 | 51.05 / 40.83 | 50.53 / 40.82 | 52.29 / 39.96 | 41.14 / 93.56 | 250.00 / 104.16 | 21.06 / 21.44 |
| ClustWorld | 61.03 / 42.91 | 61.38 / 42.91 | 60.27 / 42.95 | 54.80 / 41.35 | 54.43 / 41.36 | 52.34 / 41.22 | 111.27 / 104.00 | 321.35 / 115.95 | 21.42 / 21.45 |
| Compiler graph | 69.60 / 42.09 | 69.18 / 42.06 | 69.02 / 42.09 | 69.39 / 42.14 | 68.36 / 42.11 | 75.84 / 43.56 | 58.85 / 103.09 | 284.81 / 110.08 | 21.13 / 21.47 |
| Todo Backend | 351.44 / 61.11 | 356.40 / 61.08 | 353.06 / 61.08 | 351.44 / 61.12 | 358.62 / 61.11 | 331.19 / 59.38 | 210.73 / 142.53 | – | 41.53 / 34.00 |

### Build cost of A8.4 relative to A8.3

Positive values mean a longer build or larger peak. Wall-time changes use matched rounds. Memory differences are differences between medians in MiB.

| Workload | Fresh time [95%] | RSS | Edited time [95%] | RSS |
| --- | ---: | ---: | ---: | ---: |
| ClustKV | -0.53% [-1.20, +2.15] | -0.03 | -0.20% [-0.46, +0.83] | -0.01 |
| ClustMQ | +0.22% [-2.05, +1.48] | +0.04 | +0.02% [-1.73, +0.92] | -0.02 |
| ClustLog | +0.37% [-2.51, +1.71] | +0.05 | +0.95% [-0.03, +2.73] | -0.02 |
| ClustWorld | -0.11% [-1.11, +1.01] | -0.01 | -0.91% [-2.36, +2.42] | +0.00 |
| Compiler graph | +0.34% [-1.30, +2.17] | -0.01 | +0.91% [-1.34, +2.34] | +0.02 |
| Todo Backend | +0.26% [-1.36, +2.72] | +0.06 | -0.20% [-2.28, +1.58] | +0.03 |

### Checked LLVM emission

These [timings](cost.csv) stop at LLVM IR, before native optimization or linking. Each [module](cost.json) has 36 measured rounds per mode. The CPU modules contain five exports each. Units are milliseconds / MiB.

| Module | A8.4 | A8.3 | A8.1 | A7 | F3 | Default PURO | COLI only |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| HTTP handlers | 54.78 / 26.49 | 54.87 / 26.50 | 54.89 / 26.52 | 54.76 / 26.52 | 54.66 / 26.49 | 51.98 / 26.09 | 50.01 / 25.78 |
| Standalone Todo | 80.88 / 31.11 | 81.23 / 31.12 | 80.97 / 31.11 | 81.05 / 31.11 | 80.87 / 31.11 | 80.48 / 31.06 | 77.79 / 30.75 |
| Five kernels | 32.20 / 20.11 | 32.14 / 20.09 | 32.37 / 20.16 | 32.28 / 20.09 | 32.09 / 20.11 | 31.48 / 19.98 | 29.48 / 19.61 |
| Equivalent kernels | 33.02 / 20.37 | 33.08 / 20.39 | 32.99 / 20.38 | 33.44 / 20.38 | 32.90 / 20.36 | 32.38 / 20.24 | 30.36 / 19.80 |

### Full compiler

The [bootstrap check](bootstrap.json) measures checked emission of the compiler driver from a package of 161 sources. The same release compiler runs every selector in each of three balanced rounds. The sample is small. These times exclude building the CLI and the later Clang step used for reproduction.

| Compiler setting | Median seconds | Median peak MiB | IR bytes |
| --- | ---: | ---: | ---: |
| A8.4 | 21.384 | 2,701.12 | 220,991,966 |
| A8.3 | 21.422 | 2,704.58 | 220,991,966 |
| Default PURO | 21.646 | 2,705.55 | 221,004,178 |

The compiler rebuilt with Clang from the A8.4 output reproduced all 220,991,966 bytes of its own IR and 14 other modules. A8.4 and A8.3 emitted identical IR. The bootstrap review retains P8 and P9. The compiler source changed since the last approval for the rounded P8, P10 and P11 patches, so those remain disabled.

## Correctness and scope

The [inventory](parity.json) covers 86 programs. The default and A8.3 retain their earlier IR, status and diagnostics. A8.4 matches A8.3 acceptance, diagnostics and IR on all of them. Independent models for sieve, edit distance, histogram and radix sort check four cases each, including a source edit.

All 250 release command tests, seven CLI and compiler-mode checks and eight framed runtime tests passed. The [fragment tests](../../../../cli/tests/commands/semantic.rs) execute repeated sums, bind different widths in nested fields, verify early returns and reject unsupported neighbors. A well-formed snapshot that nominates every family still cannot hide an assertion in a helper. A seven-loop example leaves one expensive schedule on its original path and reuses an existing reduction in the last loop. A resource between two scans prints its marker exactly once after both normal completion and a forced assertion failure. The [native validation test](../../../../compiler/src/probes/validation_test.cl) checks that rejection of a partial overlap cannot reserve an unrelated block. The compiler entry point passed type checking. The [archive verifier](verify.py) reconstructs the source variants and regenerates all eight CSVs, the graph placement summary and the three record comparisons.

A8.4 remains experimental. Direct-call dependency tracking and conservative environment keys can invalidate additional work. The snapshot is bounded to 128 entries in one directory and only covers eligible one-array functions returning u64. The code budget estimates additional bytes before LLVM, so measured object growth can differ from the estimate. A deferred candidate keeps its checked source path. The default compiler does not use this selector or its cache.
