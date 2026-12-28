# A4–A6. Related bounds, helper effects and representation choices

27 December 2026 · [Compiler contract](../../../../docs/semantic-planning.md#a4-related-lengths-and-strides) · [CPU procedure](../../../universality/README.md#related-lengths-helper-effects-and-representation-costs) · [Network procedure](../../../todo/README.md#cumulative-selectors-after-f3) · [Archive verifier](verify.py)

**Release follow-up, 28 December 2026.** The 234 command tests, seven CLI and compiler-mode checks, eight framed runtime tests and the native proof invalidation probe passed. The release executable reproduced both CPU suites. It kept the results and diagnostic output of the 68 reference inputs, including four expected rejections. Recomputing the archive verified 25,450 CPU observations and 808,722,432 network responses.

A4 improved the 4,096-byte paired example by 6.55% over F3. A5 allowed three more reads across calls in its own fixture. Its throughput benefit depended on length. A6 lost 11.11–21.72% against the wide queue on the five additional graph shapes. [A7](../../2026-12-28/review/README.md) keeps the wide representation in the release candidate.

## Coverage

| Observation | A4 | A5 | A6 |
| --- | ---: | ---: | ---: |
| New reads proved in the paired-length fixture, cumulative vs F3 | 3 | 3 | 3 |
| New reads proved in the helper fixture, cumulative vs F3 | 0 | 3 | 3 |
| Existing verified reads on primary / equivalent CPU sources | 6 / 7 | 6 / 7 | 6 / 7 |
| Compact private work lists on primary / equivalent sources | 0 / 0 | 0 / 0 | 1 / 1 |
| Primary / equivalent object bytes | 13,024 / 13,144 | 13,024 / 13,144 | 12,576 / 12,688 |
| HTTP / record server checks | 12 / 14 | 12 / 14 | 12 / 14 |

The A4 and A5 CPU objects match F3 byte for byte. For A6 the compiler applies the work-list rule in the graph function only. The queue holds a four-byte initialized prefix per element. Allocation sizes still use eight bytes per element. On the primary traversal, paired A6 throughput relative to A5 was −0.41% [−1.46, +0.99]. The equivalent source measured −1.11% [−2.30, +0.23]. The small graph offers no reliable throughput improvement.

All three HTTP executables have one digest. All three binary executables have another common digest. F3 re-emitted at the same path reproduces each handler module. The archived F3 build lives in a different directory and its embedded source path has a different length. The archived object digests therefore differ. The measurements provide no evidence for a new service acceleration in A4–A6.

## How to read the measurements

The cumulative order is A3, F0–F3, A4, A5, A6. Each new checkpoint has its own CPU and network rotation. Compare a candidate with controls **in the same rotation**. Speeds taken hours apart can drift even when code bytes match. Ratios are medians of paired observations with 95% bootstrap intervals. They can differ from ratios of the displayed medians. The intervals describe these runs on one Darwin ARM64 machine. A small timing difference between identical programs cannot establish a compiler gain.

Each checkpoint was frozen as a native stage driver produced by the F3 compiler. The unoptimized driver emits LLVM IR. Apple Clang 21 builds the timed applications with `-O3 -mcpu=native`. Rust uses rustc 1.100.0. All new Clust applications retain checked arithmetic. The independent [release replay](verification.json) checks that the final release compiler reproduces the measured CPU modules. The cost comparison uses that one release compiler for every selector. The default selector remains off.

**Five workloads.** Each stage passed 1,040 oracle checks for the primary source and 1,040 for an equivalent source. ClustKV, ClustMQ, ClustLog and ClustWorld measure the same core operations as the [F3 series](../selection/README.md#five-cpu-workloads). Compiler graph measures an ordered traversal of 2,130 vertices and 15,312 edges. End-to-end compilation is measured separately. The five additional inputs cover message sizes, a world tail, a larger table and noisy log data. Every executable occupies each launch position three times on the main inputs and twice on the variations. The raw series contain 7,200 observations for A4, 8,450 for A5 and 9,800 for A6. The CSVs include frozen S6, U3, V3, F1, F2 and earlier A checkpoints alongside the controls shown below.

**Todo Backend.** The concurrent in-memory benchmark uses the existing local socket transport without PostgreSQL. Each long CRUD observation covers 917,504 requests. GET and binary observations cover 229,376 requests each. Ten HTTP modes rotate over 20 measured rounds. Six record modes rotate over 24 rounds. Every checkpoint covers 1,544 observations and 269,574,144 verified replies, including the short CRUD sweep. A3 and PURO share one verified HTTP binary. The standalone handwritten ARM64 server accepts a narrower grammar. The ARM64 codec inside Hyper is a separate control. Manual R12 uses handwritten service specialization. The measured selectors use the same Rust host and its compiler-checked contracts.

## A4 comparisons

### Concurrent Todo Backend

Median throughput and tail latency at 1,024 connections. CPU time and peak resident memory cover the CRUD server process. The final column is the paired throughput gain of A4 over the row on long CRUD.

| Mode | CRUD/s | p99 ms | GET/s | p99 ms | CPU ms | MiB | CRUD gain [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| A4 | 993,582 | 1.063 | 981,299 | 1.093 | 940.8 | 13.80 | - |
| F3 | 998,105 | 1.063 | 992,068 | 1.064 | 936.8 | 13.80 | -0.84% [-1.54, +0.30] |
| F2 | 1,000,910 | 1.087 | 989,504 | 1.058 | 934.1 | 13.83 | -0.30% [-0.78, -0.08] |
| F1 | 892,254 | 1.402 | 975,550 | 1.073 | 1041.7 | 14.05 | +10.26% [+7.13, +11.21] |
| A3 / PURO | 617,476 | 1.942 | 632,032 | 1.693 | 1507.7 | 15.19 | +56.06% [+50.78, +59.37] |
| COLI only | 419,081 | 2.794 | 423,640 | 2.530 | 2216.4 | 15.22 | +132.85% [+124.69, +136.09] |
| Rust Hyper | 439,967 | 2.784 | 482,650 | 2.283 | 2111.0 | 28.53 | +121.77% [+118.81, +123.82] |
| Handwritten ARM64 | 878,504 | 1.289 | 878,944 | 1.187 | 929.4 | 7.83 | +12.86% [+7.65, +13.43] |
| Hyper + ARM64 codec | 456,656 | 2.507 | 493,568 | 2.302 | 2036.3 | 28.49 | +115.54% [+110.15, +117.01] |
| Manual R12 | 958,210 | 1.174 | 970,632 | 1.153 | 974.4 | 13.80 | +3.15% [+0.65, +4.04] |

The framed binary workload runs in a separate server binary. Its input and response contract differ from HTTP.

| Mode | Records/s | p99 ms | MiB |
| --- | ---: | ---: | ---: |
| A4 | 1,093,570 | 1.049 | 8.45 |
| F3 | 1,109,647 | 0.954 | 8.44 |
| F2 | 1,084,056 | 1.014 | 8.39 |
| F1 | 1,089,174 | 1.013 | 8.51 |
| Queued | 792,017 | 1.608 | 9.52 |
| Manual R12 | 1,073,537 | 1.030 | 8.41 |

All connection counts, latency percentiles and process metrics are in [a4-http.csv](a4-http.csv).

### Five workloads

Median microseconds per invocation. Lower is better. The final column gives the paired throughput gain over F3 in the same rotation.

[Primary source](a4.csv)

| Workload | A4 | F3 | A3 | PURO | Rust | C++ | ARM64 | Gain [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.011 | 1.024 | 1.027 | 1.255 | 0.946 | 0.832 | 0.872 | +0.06% [-0.55%, +0.97%] |
| ClustMQ | 0.515 | 0.515 | 0.514 | 0.568 | 1.649 | 0.551 | 0.432 | +0.03% [-0.13%, +0.13%] |
| ClustLog | 176.9 | 177.0 | 177.0 | 529.3 | 173.7 | 165.8 | 145.5 | -0.01% [-0.13%, +0.13%] |
| ClustWorld | 5.138 | 5.140 | 5.139 | 155.1 | 137.3 | 121.6 | 122.7 | -0.22% [-0.55%, +0.20%] |
| Compiler graph | 15.847 | 15.812 | 15.642 | 15.811 | 11.676 | 9.640 | 8.644 | +0.24% [-1.17%, +2.05%] |


[Equivalent source](alt-a4.csv)

| Workload | A4 | F3 | A3 | PURO | Rust | C++ | ARM64 | Gain [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.014 | 1.028 | 1.033 | 1.254 | 0.948 | 0.833 | 0.855 | +0.54% [-0.39%, +1.28%] |
| ClustMQ | 0.511 | 0.511 | 0.511 | 1.697 | 1.638 | 0.550 | 0.431 | +0.11% [-0.01%, +0.24%] |
| ClustLog | 176.4 | 176.3 | 176.2 | 524.7 | 173.6 | 165.6 | 145.2 | +0.04% [-0.07%, +0.09%] |
| ClustWorld | 5.132 | 5.126 | 5.128 | 153.9 | 136.4 | 120.5 | 122.9 | -0.03% [-0.37%, +0.18%] |
| Compiler graph | 16.079 | 15.778 | 15.632 | 15.596 | 11.591 | 9.634 | 8.603 | +0.12% [-2.92%, +2.33%] |

## A5 comparisons

### Concurrent Todo Backend

Median throughput and tail latency at 1,024 connections. CPU time and peak resident memory cover the CRUD server process. The final column is the paired throughput gain of A5 over the row on long CRUD.

| Mode | CRUD/s | p99 ms | GET/s | p99 ms | CPU ms | MiB | CRUD gain [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| A5 | 978,420 | 1.233 | 980,190 | 1.179 | 955.1 | 13.80 | - |
| F3 | 974,736 | 1.232 | 984,155 | 1.118 | 958.0 | 13.80 | +0.29% [-0.80, +0.69] |
| F2 | 980,254 | 1.194 | 968,379 | 1.185 | 952.7 | 13.83 | -0.05% [-1.62, +0.34] |
| F1 | 890,899 | 1.389 | 965,560 | 1.133 | 1049.4 | 14.08 | +9.42% [+6.64, +10.85] |
| A3 / PURO | 614,635 | 1.932 | 627,954 | 1.701 | 1517.6 | 15.20 | +57.55% [+50.98, +60.22] |
| COLI only | 412,392 | 2.812 | 417,122 | 2.625 | 2253.2 | 15.22 | +137.66% [+127.16, +138.63] |
| Rust Hyper | 429,900 | 2.778 | 474,364 | 2.371 | 2163.1 | 28.55 | +125.13% [+117.44, +128.97] |
| Handwritten ARM64 | 850,616 | 1.410 | 869,104 | 1.231 | 954.0 | 7.83 | +13.22% [+5.56, +15.75] |
| Hyper + ARM64 codec | 442,683 | 2.775 | 481,393 | 2.347 | 2097.1 | 28.50 | +117.30% [+111.93, +120.01] |
| Manual R12 | 937,622 | 1.274 | 959,500 | 1.161 | 996.5 | 13.80 | +2.17% [-0.20, +5.28] |

The framed binary workload runs in a separate server binary. Its input and response contract differ from HTTP.

| Mode | Records/s | p99 ms | MiB |
| --- | ---: | ---: | ---: |
| A5 | 1,099,778 | 1.016 | 8.45 |
| F3 | 1,108,684 | 0.977 | 8.45 |
| F2 | 1,080,946 | 1.047 | 8.39 |
| F1 | 1,099,187 | 1.024 | 8.52 |
| Queued | 789,859 | 1.609 | 9.52 |
| Manual R12 | 1,070,444 | 1.066 | 8.41 |

All connection counts, latency percentiles and process metrics are in [a5-http.csv](a5-http.csv).

### Five workloads

Median microseconds per invocation. Lower is better. The final column gives the paired throughput gain over F3 in the same rotation.

[Primary source](a5.csv)

| Workload | A5 | F3 | A3 | PURO | Rust | C++ | ARM64 | Gain [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.080 | 1.077 | 1.078 | 1.332 | 1.003 | 0.884 | 0.909 | -0.22% [-0.55%, +0.27%] |
| ClustMQ | 0.549 | 0.538 | 0.549 | 0.610 | 1.738 | 0.594 | 0.460 | -0.51% [-1.63%, +0.76%] |
| ClustLog | 186.7 | 187.1 | 187.5 | 572.4 | 187.4 | 177.6 | 156.8 | -0.59% [-1.81%, -0.05%] |
| ClustWorld | 5.379 | 5.455 | 5.334 | 166.8 | 147.8 | 131.4 | 131.5 | +0.86% [-0.77%, +3.73%] |
| Compiler graph | 16.695 | 16.753 | 16.477 | 16.441 | 12.474 | 10.237 | 9.301 | +1.22% [-0.85%, +3.98%] |


[Equivalent source](alt-a5.csv)

| Workload | A5 | F3 | A3 | PURO | Rust | C++ | ARM64 | Gain [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.058 | 1.057 | 1.058 | 1.309 | 0.987 | 0.886 | 0.897 | -0.28% [-0.75%, +0.22%] |
| ClustMQ | 0.535 | 0.537 | 0.537 | 1.715 | 1.747 | 0.572 | 0.435 | +0.14% [-0.44%, +0.60%] |
| ClustLog | 180.7 | 181.6 | 177.7 | 560.1 | 174.9 | 170.3 | 150.9 | +0.14% [-0.06%, +1.22%] |
| ClustWorld | 5.200 | 5.272 | 5.188 | 162.9 | 145.0 | 128.6 | 129.4 | +0.49% [-0.62%, +2.20%] |
| Compiler graph | 16.528 | 16.650 | 16.371 | 16.439 | 12.240 | 9.962 | 8.698 | +0.05% [-2.12%, +2.28%] |

## A6 comparisons

### Concurrent Todo Backend

Median throughput and tail latency at 1,024 connections. CPU time and peak resident memory cover the CRUD server process. The final column is the paired throughput gain of A6 over the row on long CRUD.

| Mode | CRUD/s | p99 ms | GET/s | p99 ms | CPU ms | MiB | CRUD gain [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| A6 | 984,670 | 1.108 | 978,142 | 1.115 | 950.1 | 13.81 | - |
| F3 | 978,570 | 1.115 | 977,585 | 1.084 | 955.1 | 13.80 | -0.19% [-0.69, +0.47] |
| F2 | 981,559 | 1.099 | 980,118 | 1.084 | 952.8 | 13.83 | -0.31% [-0.49, +0.40] |
| F1 | 902,657 | 1.317 | 974,962 | 1.084 | 1036.9 | 14.05 | +8.60% [+7.52, +9.22] |
| A3 / PURO | 615,938 | 1.902 | 624,254 | 1.718 | 1514.0 | 15.19 | +57.94% [+56.37, +60.26] |
| COLI only | 414,878 | 2.775 | 421,540 | 2.509 | 2240.0 | 15.18 | +136.67% [+134.68, +137.76] |
| Rust Hyper | 430,554 | 2.666 | 473,823 | 2.281 | 2160.3 | 28.55 | +126.92% [+125.51, +129.04] |
| Handwritten ARM64 | 871,277 | 1.231 | 868,820 | 1.214 | 937.4 | 7.83 | +12.57% [+11.78, +13.40] |
| Hyper + ARM64 codec | 443,602 | 2.575 | 479,083 | 2.258 | 2097.2 | 28.52 | +120.39% [+118.96, +122.47] |
| Manual R12 | 968,028 | 1.161 | 972,058 | 1.088 | 967.4 | 13.80 | +1.69% [+0.68, +2.29] |

The framed binary workload runs in a separate server binary. Its input and response contract differ from HTTP.

| Mode | Records/s | p99 ms | MiB |
| --- | ---: | ---: | ---: |
| A6 | 1,101,584 | 0.982 | 8.45 |
| F3 | 1,102,831 | 0.972 | 8.44 |
| F2 | 1,083,422 | 0.992 | 8.39 |
| F1 | 1,107,528 | 1.004 | 8.50 |
| Queued | 792,486 | 1.601 | 9.52 |
| Manual R12 | 1,075,286 | 1.010 | 8.41 |

All connection counts, latency percentiles and process metrics are in [a6-http.csv](a6-http.csv).

### Five workloads

Median microseconds per invocation. Lower is better. The final column gives the paired throughput gain over F3 in the same rotation.

[Primary source](a6.csv)

| Workload | A6 | F3 | A3 | PURO | Rust | C++ | ARM64 | Gain [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.080 | 1.065 | 1.068 | 1.329 | 0.983 | 0.887 | 0.917 | -1.06% [-1.77%, -0.24%] |
| ClustMQ | 0.531 | 0.543 | 0.543 | 0.596 | 1.714 | 0.589 | 0.459 | -0.10% [-0.59%, +0.37%] |
| ClustLog | 182.0 | 184.4 | 187.6 | 565.9 | 186.5 | 177.5 | 156.0 | +0.59% [+0.04%, +1.03%] |
| ClustWorld | 5.485 | 5.319 | 5.404 | 165.4 | 146.6 | 130.2 | 130.6 | -1.17% [-2.49%, +1.42%] |
| Compiler graph | 16.627 | 16.555 | 16.492 | 16.546 | 12.382 | 10.432 | 9.064 | +1.19% [+0.09%, +2.32%] |


[Equivalent source](alt-a6.csv)

| Workload | A6 | F3 | A3 | PURO | Rust | C++ | ARM64 | Gain [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.061 | 1.060 | 1.061 | 1.312 | 0.984 | 0.889 | 0.915 | +0.11% [-0.12%, +0.45%] |
| ClustMQ | 0.547 | 0.547 | 0.549 | 1.805 | 1.755 | 0.588 | 0.455 | +0.46% [-0.48%, +1.49%] |
| ClustLog | 189.4 | 188.8 | 188.6 | 563.0 | 185.7 | 176.9 | 155.0 | -0.21% [-1.04%, +0.10%] |
| ClustWorld | 5.443 | 5.308 | 5.401 | 164.3 | 146.2 | 129.4 | 130.0 | -0.17% [-1.91%, +0.50%] |
| Compiler graph | 16.882 | 16.947 | 16.665 | 16.980 | 12.278 | 10.276 | 9.220 | -0.28% [-1.01%, +2.10%] |

## Standalone application and compiler costs

The [standalone replay](replay.csv) includes application routing, storage, transport and cleanup. The input and outputs are checked against the historical series. There are 44 measured rounds of CRUD and 22 of steady traffic. The time includes process startup.

| Mode | CRUD/s | Steady/s | CRUD peak MiB |
| --- | ---: | ---: | ---: |
| A4 | 2,287,034 | 4,188,092 | 1.73 |
| A5 | 2,316,054 | 4,247,895 | 1.73 |
| A6 | 2,330,218 | 4,224,026 | 1.73 |
| F3 | 2,326,216 | 4,213,717 | 1.73 |
| F2 | 2,350,492 | 4,228,807 | 1.73 |
| F1 | 2,329,830 | 4,203,669 | 1.73 |
| A3 | 2,330,373 | 4,263,034 | 1.72 |
| PURO | 2,340,560 | 4,243,839 | 1.73 |
| COLI | 1,883,167 | 2,913,939 | 1.73 |
| HYPER | 49,320 | 54,100 | 4.33 |
| ARM64 | 1,912,356 | 3,476,279 | 1.61 |

The [compiler comparison](cost.csv) uses one release compiler, 21 measured positions per selector and a fresh process for every observation. Cells show median checked LLVM emission time in milliseconds and median peak RSS in MiB. Linking, bootstrap and incremental compilation are outside this measurement.

| Mode | HTTP | Application | Primary | Equivalent |
| --- | ---: | ---: | ---: | ---: |
| DEFAULT | 50.86 / 26.58 | 81.02 / 31.50 | 31.87 / 20.47 | 33.86 / 20.59 |
| COLI | 49.14 / 26.17 | 78.61 / 31.09 | 30.18 / 20.00 | 31.73 / 20.09 |
| A3 | 51.05 / 26.61 | 81.69 / 31.56 | 32.49 / 20.55 | 34.38 / 20.69 |
| F3 | 53.15 / 26.91 | 81.71 / 31.53 | 32.40 / 20.58 | 34.40 / 20.70 |
| A4 | 53.24 / 26.95 | 81.66 / 31.56 | 32.27 / 20.58 | 34.87 / 20.69 |
| A5 | 53.54 / 26.92 | 81.77 / 31.56 | 32.72 / 20.58 | 34.36 / 20.69 |
| A6 | 53.43 / 26.89 | 82.04 / 31.58 | 32.40 / 20.56 | 35.37 / 20.72 |

## Focused decisions

The [diagnostic series](checks.json) uses 24 rotated timing rounds for each input. A4 and A5 each acquired three read proofs in their own examples. Each stage also matched 798 independent results per example, including empty inputs, all zeros, all maximum bytes, random data and lengths near the accumulator limit. Each application call includes construction, growth and cleanup.

| Decision | Bytes | Before ns | After ns | Gain [95%] |
| --- | ---: | ---: | ---: | ---: |
| A4 relations | 31 | 105.24 | 105.73 | -0.10% [-0.68%, +0.62%] |
| A4 relations | 4096 | 3,874.02 | 3,638.67 | +6.55% [+6.22%, +7.01%] |
| A4 relations | 65537 | 59,118.00 | 55,090.17 | +6.48% [+5.84%, +6.83%] |
| A5 effects | 31 | 317.18 | 295.78 | +7.33% [+5.54%, +8.05%] |
| A5 effects | 4096 | 8,440.42 | 8,456.38 | -0.24% [-0.86%, -0.07%] |
| A5 effects | 65537 | 122,534.83 | 122,715.17 | -0.15% [-0.20%, -0.09%] |

### Width and dispatch

All input words are 65,535. The static probe inlines the same reduction into a literal-size LLVM caller. Dynamic cases supply the size through the original descriptor. Mixed uses the listed sizes in a deterministic shuffled order. Short mixes every size from 16 through 31. The trial column uses a separate copy of the A6 reduction with the rejected lower dispatch threshold of 32. The upper bound stays fixed. A2 is the wide schedule. Units are nanoseconds per reduction.

| Call | Words | A2 | A5 | Trial 32 | A6 | A6 vs A5 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| static | 15 | 1.061 | 1.061 | 1.061 | 1.061 | +0.02% [+0.00%, +0.03%] |
| static | 16 | 1.061 | 1.061 | 1.061 | 1.061 | -0.01% [-0.01%, +0.01%] |
| static | 17 | 1.061 | 1.061 | 1.065 | 1.061 | +0.01% [-0.37%, +0.08%] |
| static | 31 | 1.564 | 1.564 | 1.564 | 1.564 | -0.02% [-0.06%, +0.02%] |
| static | 32 | 1.666 | 1.666 | 1.665 | 1.665 | +0.01% [-0.03%, +0.06%] |
| static | 33 | 1.681 | 1.680 | 1.680 | 1.681 | -0.01% [-0.02%, +0.00%] |
| static | 65536 | 3,266.930 | 1,065.750 | 1,122.391 | 1,114.578 | -0.03% [-0.56%, +0.37%] |
| static | 65537 | 3,266.540 | 1,112.762 | 1,119.373 | 1,117.063 | -0.30% [-0.65%, +0.77%] |
| static | 65538 | 3,048.952 | 3,048.619 | 3,048.286 | 3,048.936 | -0.01% [-0.07%, +0.13%] |
| dynamic | 0 | 1.325 | 1.325 | 1.325 | 1.325 | -0.01% [-0.02%, +0.01%] |
| dynamic | 1 | 1.325 | 1.590 | 1.590 | 1.590 | -0.01% [-0.41%, +0.01%] |
| dynamic | 7 | 2.913 | 3.178 | 3.178 | 3.178 | -0.00% [-0.01%, +0.01%] |
| dynamic | 15 | 4.962 | 4.250 | 4.246 | 4.243 | +0.10% [-0.94%, +0.86%] |
| dynamic | 16 | 2.913 | 2.913 | 3.177 | 2.913 | +0.00% [-0.00%, +0.01%] |
| dynamic | 17 | 3.193 | 2.913 | 4.740 | 2.913 | +0.01% [-0.32%, +0.35%] |
| dynamic | 31 | 5.032 | 5.091 | 5.296 | 5.079 | +0.15% [-0.02%, +0.73%] |
| dynamic | 32 | 7.745 | 2.165 | 2.165 | 2.166 | -0.34% [-4.50%, +0.00%] |
| dynamic | 33 | 3.993 | 2.430 | 2.430 | 2.430 | +0.01% [-0.01%, +0.05%] |
| dynamic | 63 | 6.359 | 5.199 | 5.225 | 5.204 | -0.03% [-0.36%, +0.22%] |
| dynamic | 64 | 5.307 | 2.557 | 2.557 | 2.557 | -0.02% [-0.05%, +0.00%] |
| dynamic | 257 | 15.186 | 6.329 | 5.984 | 5.986 | +5.67% [+5.03%, +6.06%] |
| dynamic | 4097 | 209.107 | 72.764 | 72.092 | 73.252 | +0.06% [-0.11%, +0.12%] |
| dynamic | 65536 | 3,268.875 | 1,120.766 | 1,123.695 | 1,128.250 | +0.00% [-0.43%, +0.58%] |
| dynamic | 65537 | 3,271.175 | 1,116.730 | 1,118.722 | 1,118.714 | -0.09% [-0.18%, +0.19%] |
| dynamic | 65538 | 3,049.603 | 3,048.278 | 3,048.286 | 3,048.270 | +0.02% [+0.00%, +0.04%] |
| dynamic | 131073 | 6,093.403 | 6,091.403 | 6,092.081 | 6,091.387 | +0.00% [-0.02%, +0.02%] |
| mixed | all | 911.305 | 679.075 | 678.998 | 679.303 | -0.01% [-0.10%, +0.11%] |
| short | all | 4.941 | 5.240 | 5.286 | 5.505 | -7.36% [-10.40%, +10.53%] |

In the short mix, A6 relative to the 32-word trial measured -5.24% [-11.13%, +1.42%]. The inputs for the full mix include long reductions that dominate the work. The separate static-caller test below compiles ordinary Clust programs. Each program builds a fresh array with a known number of pushes and returns its sum. A6 skips the second loop for the short-only cases. Object sizes include the whole module.

| Words | A5 IR bytes | A6 IR bytes | A5 object bytes | A6 object bytes |
| --- | ---: | ---: | ---: | ---: |
| 1 | 47319 | 46533 | 368 | 368 |
| 15 | 60566 | 59780 | 1904 | 1904 |
| 16 | 61518 | 60732 | 1904 | 1904 |
| 17 | 62466 | 61680 | 2096 | 2096 |
| 31 | 75896 | 75110 | 2112 | 2112 |
| 32 | 76864 | 76820 | 2096 | 2096 |
| 33 | 77832 | 77788 | 2320 | 2320 |

### Ordered traversal

The graph function in the primary module changed from 429 to 398 ARM64 instruction lines. The two measured modules also ran on generated CSR graphs. These have one incoming tree edge per non-root vertex and a known FIFO order. Times in this table are microseconds per traversal.

| Shape | Vertices | A5 µs | A6 µs | Gain [95%] |
| --- | ---: | ---: | ---: | ---: |
| chain | 4,096 | 13.183 | 15.807 | -16.60% [-16.66%, -16.49%] |
| tree | 32,767 | 96.721 | 125.615 | -21.72% [-22.74%, -20.56%] |
| wide | 262,144 | 991.375 | 1,135.062 | -14.03% [-15.84%, -0.41%] |
| star | 1,048,576 | 3,935.459 | 4,663.688 | -15.62% [-15.95%, -14.58%] |
| large-tree | 1,048,576 | 3,538.542 | 3,978.188 | -11.11% [-11.49%, -10.66%] |

In separate instrumented builds the traversal records every dequeued vertex. F3 and A6 agree on the entire visit sequence, ordered allocation sizes, frees and fault outcomes. Valid cases also match an independent breadth-first walk. Malformed cases enter the checked function directly, bypassing the CPU benchmark’s normal input validation. The [probe](../../../universality/advance_probe.c) redirects allocator and abort calls only in these copies.

| Fixture | Reference | Cases | Forced failures | Live allocations at exit |
| --- | ---: | ---: | ---: | ---: |
| relations | f3 / a4 | 1 | 5 | 0 |
| effects | f3 / a5 | 1 | 15 | 0 |
| graph | f3 / a6 | 11 | 19 | 0 |

## What the architecture can do

| Component | Implemented behavior | Boundary |
| --- | --- | --- |
| LIRA | Identify reductions, repeated updates, literal record predicates, key domains, typed element and nested field paths, loop guards, scaled indices, related lengths, service turns and work-list candidates on typed MIR. | Before COLI the result is conditional. No physical slot or early instruction number is carried into emission. |
| COLI and SEAL | Validate the source, rebind proposals to the checked graph, prove prefix bounds, preserve checked errors and cleanup, distinguish independent writes, classify direct helper calls and verify buffer lifetimes. | An opaque effect, incompatible path, unsupported layout or exhausted proof budget preserves the checked implementation. |
| ARCO | Choose portable or ARM64 weighted reductions, accumulator width, private queue stride, indexed service dispatch, private point storage and direct byte-buffer access. | Each decision needs an eligible representation. Service decisions also require an explicit host contract. |
| PURO and LLVM | Implement the chosen layout and access plans, keep checked fallbacks, maintain a verified running sum, specialize byte operations and lower to native code. | LLVM selects machine instructions. The compiler has no dependency on Todo route names or graph function names. |

The default compiler remains native Clust with its existing PURO settings. The [A7 review](../../2026-12-28/review/README.md) records independent applications, build time and memory after edits, compiler reproduction and per-rule release decisions.
