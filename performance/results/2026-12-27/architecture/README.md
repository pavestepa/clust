# LIRA, SEAL and ARCO on Apple Silicon

[Design](../../../../docs/semantic-planning.md#lira-seal-and-arco) · [Checkpoints](../../../../docs/native-compiler-checkpoints.md#lira-seal-and-arco) · [Reproduction](../../../universality/README.md#lira-seal-and-arco)

## What changed

**A2 improved ClustKV throughput by 23.5% over V3 on the main input.** SEAL proved four reads of the input safe across independent writes to a private table. In both source forms the normalized ARM64 listing for KV shrank from 124 to 84 lines. The other four listings matched V3. A3 retained the improvement on KV. The large KV input had no conclusive gain on repeat.

| Stage | Change | Evidence |
| --- | --- | --- |
| A0 | Split LIRA discovery, SEAL validation and ARCO selection. | Both application modules match V3 byte for byte. |
| A1 | Track two live indices and a constant offset. | Two reads in `window` in the [additional source](../../../universality/planning.cl). Both five-kernel modules still match V3. |
| A2 | Certify independent private writes. | Four input reads in KV and one in `gather`. The two application objects shrink by 448 and 440 bytes. |
| A3 | Compare wide and narrow unsigned reductions on ARM64. | One guarded `u16` reduction in `words`. Both five-kernel modules are identical to A2. Small inputs can pay for an unused branch. |

The five [CPU kernels](../../../universality/README.md#contracts) implement a lookup table, frame parsing, record counting, a 32-tick simulation and ordered traversal of a frozen compiler graph with 2,130 nodes and 15,312 edges. The results describe those operations. They exclude network I/O and whole application startup. The separately measured compiler task emits LLVM IR.

## Latest comparisons

Each ratio is the median of control time divided by candidate time in the same round. Values above one favor Clust. Brackets give paired 95% bootstrap intervals using 5,000 resamples. Ratios can differ from a quotient of the displayed medians.

| Workload | A3 vs V3 [95%] | A3 vs PURO [95%] | A3 vs Rust | A3 vs C++ | A3 vs ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.237× [1.230, 1.247] | 1.237× [1.198, 1.245] | 0.927× | 0.827× | 0.841× |
| ClustMQ | 1.000× [0.999, 1.004] | 1.104× [1.102, 1.107] | 3.200× | 1.075× | 0.842× |
| ClustLog | 0.998× [0.998, 1.000] | 2.973× [2.961, 3.048] | 0.982× | 0.937× | 0.822× |
| ClustWorld | 1.003× [0.995, 1.010] | 31.116× [30.197, 31.709] | 27.664× | 24.099× | 24.084× |
| Compiler graph | 0.995× [0.946, 1.033] | 0.962× [0.950, 0.989] | 0.742× | 0.614× | 0.534× |

The improvements for MQ, Log and World over PURO predate A0. The handwritten World control simulates every tick. The S series had already collapsed all 32 ticks into one update when only the checksum escapes. This comparison measures that algorithmic difference. On the graph A3 was 3.8% behind PURO in this run. The comparison to V3 is inconclusive, and the graph still takes substantially longer than the handwritten implementation.

### Repeat on the same binaries

A [second run](architecture-repeat.json) with 30 pairs per input kept the exact linked A3 and V3 executables. Only the main KV input shows a repeatable improvement in this group. Variants remain in the stage CSVs even when their point estimates disagree.

| Input | A3, µs | V3, µs | A3 throughput [95%] |
| --- | ---: | ---: | ---: |
| kv | 1.072 | 1.332 | 1.242× [1.236, 1.245] |
| kv-large | 134.710 | 143.418 | 1.058× [0.993, 1.140] |
| mq | 0.550 | 0.549 | 0.998× [0.982, 1.009] |
| graph | 16.536 | 16.563 | 0.992× [0.969, 1.029] |

## Comparisons after every stage

Each stage used the original and an [equivalent source form](../../../universality/equivalent.cl). Every CSV records eight implementations, all five primary inputs, five variations, intervals and process peak RSS. Each JSON records the raw observations, input hashes, compiler and executable hashes, tool versions and selected plans. Object sizes include all five exports.

### Original source relative to frozen V3

| Stage | ClustKV | ClustMQ | ClustLog | ClustWorld | Compiler graph | Object bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [A0](a0.csv) · [samples](a0.json) | 0.999× | 0.999× | 1.002× | 1.000× | 0.990× | 13,472 |
| [A1](a1.csv) · [samples](a1.json) | 1.002× | 1.000× | 1.000× | 0.994× | 1.002× | 13,472 |
| [A2](a2.csv) · [samples](a2.json) | 1.235× | 1.000× | 1.000× | 1.003× | 1.001× | 13,024 |
| [A3](a3.csv) · [samples](a3.json) | 1.237× | 1.000× | 0.998× | 1.003× | 0.995× | 13,024 |

### Alternate source relative to frozen V3

| Stage | ClustKV | ClustMQ | ClustLog | ClustWorld | Compiler graph | Object bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [A0](alt-a0.csv) · [samples](alt-a0.json) | 0.999× | 1.003× | 1.004× | 0.998× | 0.988× | 13,584 |
| [A1](alt-a1.csv) · [samples](alt-a1.json) | 0.997× | 0.998× | 0.999× | 1.005× | 0.979× | 13,584 |
| [A2](alt-a2.csv) · [samples](alt-a2.json) | 1.235× | 1.003× | 0.999× | 1.000× | 0.966× | 13,144 |
| [A3](alt-a3.csv) · [samples](alt-a3.json) | 1.229× | 0.998× | 1.001× | 0.999× | 0.989× | 13,144 |

### Original source relative to frozen PURO

| Stage | ClustKV | ClustMQ | ClustLog | ClustWorld | Compiler graph | Object bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [A0](a0.csv) · [samples](a0.json) | 1.000× | 1.113× | 2.971× | 30.099× | 0.974× | 13,472 |
| [A1](a1.csv) · [samples](a1.json) | 1.011× | 1.106× | 3.019× | 30.503× | 0.987× | 13,472 |
| [A2](a2.csv) · [samples](a2.json) | 1.238× | 1.105× | 2.983× | 30.063× | 1.008× | 13,024 |
| [A3](a3.csv) · [samples](a3.json) | 1.237× | 1.104× | 2.973× | 31.116× | 0.962× | 13,024 |

### Alternate source relative to frozen PURO

| Stage | ClustKV | ClustMQ | ClustLog | ClustWorld | Compiler graph | Object bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [A0](alt-a0.csv) · [samples](alt-a0.json) | 1.000× | 3.340× | 3.001× | 29.995× | 0.989× | 13,584 |
| [A1](alt-a1.csv) · [samples](alt-a1.json) | 1.000× | 3.320× | 2.987× | 30.350× | 0.998× | 13,584 |
| [A2](alt-a2.csv) · [samples](alt-a2.json) | 1.239× | 3.349× | 2.989× | 30.311× | 0.980× | 13,144 |
| [A3](alt-a3.csv) · [samples](alt-a3.json) | 1.241× | 3.320× | 2.976× | 30.351× | 0.985× | 13,144 |

### Original source in microseconds per call

Lower times are better. The Clust column uses the selector in the second column. All controls were measured again with each stage.

| Workload | Stage | Clust | PURO | S6 | U3 | V3 | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | A0 | 1.241 | 1.241 | 1.242 | 1.244 | 1.241 | 0.933 | 0.831 | 0.889 |
| ClustKV | A1 | 1.254 | 1.300 | 1.305 | 1.302 | 1.281 | 0.958 | 0.850 | 0.886 |
| ClustKV | A2 | 1.054 | 1.285 | 1.283 | 1.292 | 1.289 | 0.964 | 0.855 | 0.873 |
| ClustKV | A3 | 1.053 | 1.287 | 1.290 | 1.302 | 1.302 | 0.971 | 0.863 | 0.871 |
| ClustMQ | A0 | 0.520 | 0.579 | 0.523 | 0.523 | 0.520 | 1.665 | 0.558 | 0.437 |
| ClustMQ | A1 | 0.522 | 0.578 | 0.526 | 0.526 | 0.521 | 1.674 | 0.561 | 0.438 |
| ClustMQ | A2 | 0.514 | 0.568 | 0.517 | 0.516 | 0.513 | 1.641 | 0.551 | 0.432 |
| ClustMQ | A3 | 0.514 | 0.568 | 0.516 | 0.517 | 0.514 | 1.645 | 0.552 | 0.433 |
| ClustLog | A0 | 179.639 | 533.506 | 180.241 | 179.034 | 179.602 | 176.176 | 168.265 | 147.210 |
| ClustLog | A1 | 178.382 | 547.033 | 178.314 | 178.735 | 178.546 | 175.880 | 167.428 | 148.693 |
| ClustLog | A2 | 176.730 | 528.993 | 176.590 | 176.674 | 176.872 | 173.790 | 165.592 | 145.460 |
| ClustLog | A3 | 176.929 | 527.408 | 176.773 | 176.820 | 176.702 | 173.852 | 166.003 | 145.734 |
| ClustWorld | A0 | 5.178 | 155.210 | 5.153 | 5.159 | 5.199 | 137.970 | 122.196 | 122.813 |
| ClustWorld | A1 | 5.209 | 162.463 | 5.165 | 5.167 | 5.168 | 143.954 | 123.326 | 128.336 |
| ClustWorld | A2 | 5.133 | 154.671 | 5.131 | 5.141 | 5.163 | 137.161 | 121.304 | 124.469 |
| ClustWorld | A3 | 5.147 | 163.061 | 5.170 | 5.151 | 5.166 | 144.052 | 126.226 | 125.236 |
| Compiler graph | A0 | 15.837 | 15.569 | 15.914 | 16.036 | 15.823 | 11.629 | 9.942 | 8.764 |
| Compiler graph | A1 | 16.040 | 15.914 | 16.228 | 15.915 | 16.274 | 12.123 | 10.060 | 8.836 |
| Compiler graph | A2 | 15.717 | 15.817 | 16.255 | 15.596 | 15.688 | 11.626 | 9.826 | 8.622 |
| Compiler graph | A3 | 16.427 | 15.637 | 16.132 | 15.858 | 16.007 | 12.065 | 9.952 | 8.641 |

### Alternate source in microseconds per call

| Workload | Stage | Clust | PURO | S6 | U3 | V3 | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | A0 | 1.299 | 1.302 | 1.294 | 1.299 | 1.300 | 0.959 | 0.853 | 0.871 |
| ClustKV | A1 | 1.285 | 1.290 | 1.286 | 1.284 | 1.281 | 0.959 | 0.845 | 0.866 |
| ClustKV | A2 | 1.051 | 1.280 | 1.284 | 1.281 | 1.290 | 0.974 | 0.834 | 0.854 |
| ClustKV | A3 | 1.050 | 1.306 | 1.308 | 1.306 | 1.298 | 0.970 | 0.838 | 0.868 |
| ClustMQ | A0 | 0.516 | 1.725 | 1.726 | 0.522 | 0.519 | 1.664 | 0.558 | 0.438 |
| ClustMQ | A1 | 0.520 | 1.716 | 1.718 | 0.522 | 0.518 | 1.661 | 0.554 | 0.437 |
| ClustMQ | A2 | 0.512 | 1.719 | 1.704 | 0.516 | 0.513 | 1.650 | 0.551 | 0.434 |
| ClustMQ | A3 | 0.512 | 1.707 | 1.709 | 0.517 | 0.512 | 1.666 | 0.552 | 0.433 |
| ClustLog | A0 | 178.531 | 537.741 | 535.292 | 178.548 | 179.167 | 176.049 | 167.939 | 146.984 |
| ClustLog | A1 | 178.232 | 529.736 | 531.133 | 177.617 | 177.895 | 176.094 | 167.992 | 146.467 |
| ClustLog | A2 | 176.656 | 530.350 | 526.118 | 176.672 | 176.729 | 173.986 | 165.794 | 145.624 |
| ClustLog | A3 | 176.787 | 527.848 | 530.331 | 176.821 | 176.822 | 173.939 | 166.138 | 147.108 |
| ClustWorld | A0 | 5.217 | 154.902 | 160.815 | 5.169 | 5.177 | 138.536 | 122.773 | 126.090 |
| ClustWorld | A1 | 5.162 | 157.919 | 158.034 | 5.186 | 5.176 | 139.542 | 123.439 | 125.079 |
| ClustWorld | A2 | 5.177 | 162.382 | 162.074 | 5.172 | 5.161 | 139.388 | 127.408 | 127.899 |
| ClustWorld | A3 | 5.162 | 157.381 | 162.095 | 5.157 | 5.149 | 142.660 | 123.369 | 126.513 |
| Compiler graph | A0 | 15.931 | 15.770 | 15.515 | 15.351 | 15.801 | 11.672 | 9.896 | 8.713 |
| Compiler graph | A1 | 15.889 | 15.880 | 15.474 | 15.578 | 15.743 | 11.843 | 9.888 | 8.712 |
| Compiler graph | A2 | 16.512 | 16.357 | 16.211 | 16.126 | 16.047 | 12.197 | 10.051 | 8.637 |
| Compiler graph | A3 | 16.017 | 15.893 | 16.165 | 16.064 | 15.915 | 11.947 | 9.955 | 8.701 |

## The ARCO choice on contiguous words

The [diagnostic](architecture-cost.json) times an isolated Clust sum over preallocated arrays of 65,535-valued words. The [C caller](../../../universality/architecture_probe.c) checks the fault pointer and accumulates the results. Only the private function name and linkage are changed for this test. The harness verifies the aggregate after every batch, alternates order and keeps 24 pairs per size after warmup. This experiment excludes allocation and conversion. The full diagnostic object grows from 4,512 to 5,056 bytes.

| Words | A2, ns | A3, ns | A3 vs A2 [95%] |
| --- | ---: | ---: | ---: |
| 0 | 2.527 | 2.528 | 1.000× [0.993, 1.014] |
| 1 | 1.525 | 1.827 | 0.834× [0.833, 0.839] |
| 7 | 2.924 | 3.200 | 0.915× [0.910, 0.929] |
| 15 | 3.878 | 4.235 | 0.928× [0.902, 0.947] |
| 16 | 2.933 | 2.923 | 1.000× [0.983, 1.010] |
| 17 | 3.204 | 2.948 | 1.084× [1.078, 1.091] |
| 31 | 5.090 | 4.878 | 1.024× [1.003, 1.070] |
| 32 | 3.468 | 1.924 | 1.792× [1.777, 1.805] |
| 63 | 6.444 | 5.240 | 1.223× [1.213, 1.232] |
| 64 | 5.077 | 2.300 | 2.233× [2.179, 2.269] |
| 257 | 13.839 | 5.386 | 2.578× [2.569, 2.605] |
| 4,097 | 198.150 | 69.078 | 2.844× [2.765, 2.887] |
| 65,536 | 3047.531 | 1042.312 | 2.935× [2.925, 2.950] |
| 65,537 | 3122.024 | 1074.738 | 2.952× [2.832, 2.981] |
| 65,538 | 3069.119 | 3049.936 | 1.001× [1.000, 1.001] |
| 131,073 | 6082.031 | 6436.859 | 1.000× [0.985, 1.000] |

For 65,537 maximum words the sum equals the largest unsigned 32-bit integer. The next size requires the wide path. The estimate predicts a crossover at 16 words. That size is effectively tied here. At 1, 7 and 15 words the wide path still pays dispatch overhead, losing about 7–17% in throughput. At 65,537 words A3 reaches 2.95× A2. These results support testing a cheaper dispatch or a statically known range before enabling this choice by default.

## Compiler time and memory

The [application emission study](architecture-compile.json) rotates eight modes for 16 measured rounds after warmup. Both historical executables and the current CLI process the same five-kernel source with checked arithmetic. The last two columns give one observation per current mode on the same compiler sources. They provide a scale estimate only. Times include process startup and LLVM output to a temporary file. Native assembly and linking are excluded.

| Compiler | Kernels, ms | RSS, MiB | Throughput vs current PURO [95%] | Compiler, s | RSS, MiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| Frozen PURO | 31.181 | 17.90 | 1.023× [1.018, 1.027] | — | — |
| Frozen V3 | 32.873 | 20.16 | 0.971× [0.965, 0.980] | — | — |
| Current PURO | 31.898 | 20.26 | 1.000× [1.000, 1.000] | 21.108 | 2453.0 |
| Current V3 | 32.435 | 20.34 | 0.984× [0.978, 0.996] | 21.020 | 2453.2 |
| A0 | 32.215 | 20.25 | 0.997× [0.980, 1.004] | 21.026 | 2445.8 |
| A1 | 32.048 | 20.26 | 0.995× [0.982, 1.007] | 21.142 | 2443.0 |
| A2 | 32.227 | 20.30 | 0.996× [0.983, 1.001] | 21.421 | 2463.3 |
| A3 | 32.422 | 20.35 | 0.991× [0.981, 0.995] | 21.354 | 2442.5 |

A3 takes about 1% longer than the current default on the application source by paired measurement. The frozen executables also differ in compiler source and bootstrap history. Their difference from the current release cannot be attributed solely to analysis.

## Verification and limits

- Each measured build passed 1,040 result checks. The eight series contain 12,800 timed samples. Within each series all eight implementations rotate over 24 rounds on each primary input and 16 on each variation.
- The [release replay](architecture-checks.json) reproduces all eight stage IR hashes. A separate model checked 804 inputs per selector for V3 and A0–A3, including zero, random and maximum values. The same file records the assembly comparison and allocator traces. V3 and A3 agree on normal cleanup and three injected failures at the first allocation. This does not cover every allocation site.
- For [68 ordinary inputs](architecture-parity.json), including four rejected programs, the current default matches frozen PURO. Every A stage matches V3 output and diagnostics. The CLI tests separately exercise an uncovered branch, stale operands, overflow location, mutable aliases and projected fields.
- The [compiler rebuild](architecture-self.json) uses the same 156 sources for all current modes. A0 and A1 reproduce the V3 compiler module. A2 and A3 agree with one another. The A3-generated compiler, linked with the native adapter, reproduces the application hashes, the five additional program hashes and the complete 211,719,725-byte A3 compiler module. The verification compiler uses Clang `-O0` and is excluded from throughput results.
- The release test runs passed 34 semantic and PURO trial cases, seven compiler mode and CLI cases and 93 additional A3 checks of collections, regions and destruction. The native validation probe and ten model and measurement tests also passed.
- The release build kept the existing bootstrap review gate. It skipped rounded P8, P10 and P11 because the compiler IR changed. The default application mode remains PURO. A0–A3 require explicit selection.

## Environment

The host ran macOS 26.6.2 on ARM64 with Apple Clang 21.0.0, Rust 1.100.0 and Python 3.9.6. The working tree started from `15be012` with U and V work in progress. Frozen PURO, S6, U3 and V3 identify the exact reference executables in the raw files. Stage drivers were built at each checkpoint. The final CLI reproduced their application IR. Clust applications used release mode with checked overflow and Clang `-O3 -mcpu=native`. See the [previous V series](../../2026-12-26/symbolic/README.md) for the frozen reference and the [benchmark procedure](../../../universality/README.md#lira-seal-and-arco) for the required local artifacts.
