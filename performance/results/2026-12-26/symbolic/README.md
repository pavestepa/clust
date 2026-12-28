# Typed symbolic analysis on Apple Silicon

[Design](../../../../docs/semantic-planning.md#typed-symbolic-analysis) · [Checkpoints](../../../../docs/native-compiler-checkpoints.md#typed-symbolic-analysis) · [Reproduction](../../../universality/README.md#typed-symbolic-analysis)

## What the V stages changed

**V2 removed two bounds checks in the MQ frame header.** V0 and V1 produced the same LLVM module as U3 on the original five workloads. On the alternate module V0 proved an additional read in the helper `measure`. V1 added no site there. V2 covered the two MQ reads on both modules. V3 produced identical IR to V2 on both. The new field and reduction proofs are exercised separately below.

The 30-pair repeat found a 5.3% throughput gain over U3 on frames with seven payload bytes. The original MQ case and the graph were inconclusive on repeat. The large gains on Log and World versus PURO already existed in U3. No change to the default compiler is warranted by these results.

These [five CPU kernels](../../../universality/README.md#contracts) implement a private lookup table, frame parsing, record counting, a byte simulation and a breadth-first traversal of a frozen compiler call graph with 2,130 nodes and 15,312 edges. The tests exclude network service time. Full compiler LLVM emission is measured separately below.

## Paired comparisons after each stage

Throughput is the median of control time divided by candidate time within each round. Values above one favor the candidate. The CSV for every stage includes all seven implementations, process RSS, the five main fixtures and five variations. Object bytes cover all five exports together. Each JSON holds the raw observations, source and binary hashes, and selected plans.

### Original module relative to checked PURO

| Stage | ClustKV | ClustMQ | ClustLog | ClustWorld | Compiler graph | Object bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [V0](v0.csv) · [samples](v0.json) | 0.997× | 1.102× | 3.006× | 31.185× | 0.996× | 13,584 |
| [V1](v1.csv) · [samples](v1.json) | 0.997× | 1.122× | 3.035× | 31.452× | 0.983× | 13,584 |
| [V2](v2.csv) · [samples](v2.json) | 0.997× | 1.116× | 3.004× | 30.606× | 0.961× | 13,472 |
| [V3](v3.csv) · [samples](v3.json) | 1.000× | 1.127× | 3.051× | 30.813× | 0.987× | 13,472 |

### Original module relative to U3

| Stage | ClustKV | ClustMQ | ClustLog | ClustWorld | Compiler graph | Object bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [V0](v0.csv) · [samples](v0.json) | 0.997× | 1.000× | 0.996× | 0.985× | 0.988× | 13,584 |
| [V1](v1.csv) · [samples](v1.json) | 1.002× | 1.003× | 0.979× | 1.004× | 1.002× | 13,584 |
| [V2](v2.csv) · [samples](v2.json) | 1.000× | 1.010× | 0.995× | 0.989× | 0.973× | 13,472 |
| [V3](v3.csv) · [samples](v3.json) | 1.001× | 1.017× | 0.992× | 0.999× | 0.974× | 13,472 |

### Alternate module relative to U3

| Stage | ClustKV | ClustMQ | ClustLog | ClustWorld | Compiler graph | Object bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [V0](alt-v0.csv) · [samples](alt-v0.json) | 0.999× | 1.012× | 0.999× | 1.004× | 1.003× | 13,688 |
| [V1](alt-v1.csv) · [samples](alt-v1.json) | 1.003× | 1.027× | 1.002× | 1.014× | 1.005× | 13,688 |
| [V2](alt-v2.csv) · [samples](alt-v2.json) | 1.000× | 1.013× | 0.995× | 0.994× | 1.011× | 13,584 |
| [V3](alt-v3.csv) · [samples](alt-v3.json) | 1.000× | 1.002× | 0.986× | 1.012× | 1.000× | 13,584 |

The [alternate source](../../../universality/equivalent.cl) changes the Clust loop and helper structure in MQ, Log and World while keeping the KV and graph controls. Each Clust reference is compiled on the same form as its candidate. Compare ratios within one series.

## Medians per call after each stage

Times are in microseconds. Lower is faster. Each row uses controls from its own measurement round series. Median paired ratios can differ from ratios of separate medians.

### Original source

| Workload | Stage | Clust | PURO | S6 | U3 | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | V0 | 1.334 | 1.321 | 1.327 | 1.332 | 0.977 | 0.851 | 0.895 |
| ClustKV | V1 | 1.335 | 1.330 | 1.335 | 1.338 | 0.992 | 0.903 | 0.883 |
| ClustKV | V2 | 1.336 | 1.331 | 1.337 | 1.337 | 0.990 | 0.896 | 0.920 |
| ClustKV | V3 | 1.326 | 1.326 | 1.330 | 1.326 | 0.979 | 0.884 | 0.929 |
| ClustMQ | V0 | 0.550 | 0.609 | 0.534 | 0.540 | 1.776 | 0.592 | 0.461 |
| ClustMQ | V1 | 0.559 | 0.623 | 0.559 | 0.558 | 1.726 | 0.581 | 0.454 |
| ClustMQ | V2 | 0.561 | 0.620 | 0.563 | 0.564 | 1.786 | 0.598 | 0.467 |
| ClustMQ | V3 | 0.541 | 0.621 | 0.561 | 0.566 | 1.801 | 0.593 | 0.468 |
| ClustLog | V0 | 183.257 | 570.956 | 183.553 | 183.320 | 183.572 | 174.098 | 153.365 |
| ClustLog | V1 | 191.799 | 575.341 | 183.853 | 190.753 | 186.036 | 177.906 | 155.612 |
| ClustLog | V2 | 190.022 | 575.799 | 191.764 | 191.708 | 187.116 | 180.462 | 158.290 |
| ClustLog | V3 | 188.477 | 572.828 | 190.064 | 193.526 | 188.135 | 179.706 | 160.116 |
| ClustWorld | V0 | 5.273 | 165.730 | 5.253 | 5.238 | 146.864 | 129.193 | 130.875 |
| ClustWorld | V1 | 5.313 | 166.546 | 5.317 | 5.380 | 148.014 | 131.143 | 131.267 |
| ClustWorld | V2 | 5.473 | 167.409 | 5.546 | 5.278 | 148.368 | 131.637 | 132.225 |
| ClustWorld | V3 | 5.473 | 166.588 | 5.365 | 5.415 | 147.851 | 131.145 | 131.393 |
| Compiler graph | V0 | 16.098 | 16.073 | 16.019 | 16.090 | 12.383 | 9.812 | 8.936 |
| Compiler graph | V1 | 16.507 | 16.353 | 16.557 | 16.624 | 12.385 | 10.199 | 9.034 |
| Compiler graph | V2 | 17.031 | 16.489 | 16.803 | 16.757 | 12.480 | 10.345 | 9.193 |
| Compiler graph | V3 | 17.023 | 16.791 | 17.197 | 16.390 | 12.476 | 10.210 | 9.371 |

### Alternate source

| Workload | Stage | Clust | PURO | S6 | U3 | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | V0 | 1.334 | 1.333 | 1.335 | 1.334 | 0.982 | 0.887 | 0.883 |
| ClustKV | V1 | 1.334 | 1.331 | 1.333 | 1.336 | 0.993 | 0.891 | 0.901 |
| ClustKV | V2 | 1.337 | 1.336 | 1.335 | 1.336 | 0.990 | 0.863 | 0.911 |
| ClustKV | V3 | 1.334 | 1.334 | 1.335 | 1.333 | 0.981 | 0.881 | 0.910 |
| ClustMQ | V0 | 0.534 | 1.750 | 1.768 | 0.540 | 1.726 | 0.588 | 0.445 |
| ClustMQ | V1 | 0.535 | 1.775 | 1.802 | 0.556 | 1.717 | 0.585 | 0.451 |
| ClustMQ | V2 | 0.551 | 1.832 | 1.831 | 0.557 | 1.765 | 0.594 | 0.458 |
| ClustMQ | V3 | 0.553 | 1.830 | 1.830 | 0.550 | 1.773 | 0.587 | 0.454 |
| ClustLog | V0 | 184.577 | 569.980 | 567.046 | 187.220 | 180.693 | 176.730 | 155.908 |
| ClustLog | V1 | 184.494 | 569.027 | 569.310 | 186.723 | 181.299 | 173.620 | 155.633 |
| ClustLog | V2 | 189.568 | 571.061 | 572.251 | 190.490 | 184.836 | 178.684 | 154.781 |
| ClustLog | V3 | 188.604 | 573.617 | 571.195 | 187.340 | 185.927 | 178.460 | 155.599 |
| ClustWorld | V0 | 5.250 | 166.412 | 167.024 | 5.288 | 147.436 | 130.906 | 131.835 |
| ClustWorld | V1 | 5.317 | 166.291 | 166.553 | 5.521 | 148.105 | 131.881 | 132.394 |
| ClustWorld | V2 | 5.493 | 166.621 | 167.022 | 5.428 | 148.368 | 131.989 | 131.860 |
| ClustWorld | V3 | 5.490 | 166.952 | 166.985 | 5.572 | 148.618 | 131.783 | 132.277 |
| Compiler graph | V0 | 16.576 | 16.348 | 16.314 | 16.720 | 12.377 | 10.235 | 8.893 |
| Compiler graph | V1 | 16.655 | 16.753 | 16.781 | 16.648 | 12.426 | 10.219 | 8.951 |
| Compiler graph | V2 | 16.894 | 16.775 | 16.562 | 17.040 | 12.456 | 10.281 | 9.152 |
| Compiler graph | V3 | 17.007 | 16.750 | 16.819 | 16.936 | 12.440 | 10.257 | 9.304 |

### Paired throughput with 95% bootstrap intervals

| Input | Original vs U3 | Alternate vs U3 | Original vs PURO |
| --- | ---: | ---: | ---: |
| kv | 1.001× [0.998, 1.005] | 1.000× [0.998, 1.001] | 1.000× [0.996, 1.002] |
| mq | 1.017× [1.007, 1.024] | 1.002× [0.994, 1.016] | 1.127× [1.100, 1.148] |
| logs | 0.992× [0.982, 1.029] | 0.986× [0.956, 1.007] | 3.051× [2.999, 3.098] |
| world | 0.999× [0.974, 1.016] | 1.012× [0.960, 1.056] | 30.813× [30.064, 31.532] |
| graph | 0.974× [0.936, 0.991] | 1.000× [0.990, 1.027] | 0.987× [0.965, 1.007] |
| mq-7 | 1.047× [1.027, 1.070] | 1.053× [1.047, 1.064] | 1.005× [0.992, 1.017] |
| mq-255 | 1.000× [0.982, 1.010] | 1.012× [0.998, 1.054] | 1.205× [1.192, 1.213] |
| kv-large | 1.018× [0.889, 1.115] | 1.016× [0.872, 1.091] | 1.020× [0.969, 1.039] |
| world-tail | 0.981× [0.942, 1.030] | 0.977× [0.948, 1.039] | 30.941× [30.480, 31.825] |
| logs-noise | 0.993× [0.988, 1.003] | 1.002× [0.992, 1.007] | 1.058× [1.030, 1.076] |

## Rechecks of the apparent gains and losses

The [assembly comparison](symbolic-checks.json) removes comments and normalizes local labels in the exported functions. Both modules retained identical KV, Log, World and graph bodies relative to U3. MQ changed from 206 to 196 normalized lines on the original and from 210 to 200 on the alternate. This comparison does not fix code placement or all helper bodies.

In the first series the graph was 0.974× U3 and the main MQ case was 1.017×. A [two-implementation repeat](symbolic-repeat.json) alternated the exact original V3 and frozen U3 executables for 30 measured pairs. Only the short-frame improvement persisted with an interval excluding one. Treat the other differences as unresolved.

| Input | V3, µs | Control, µs | V3 throughput [95%] |
| --- | ---: | ---: | ---: |
| graph | 16.462 | 16.524 | 0.994× [0.976, 1.023] |
| mq | 0.526 | 0.531 | 1.002× [0.994, 1.012] |
| mq-7 | 0.433 | 0.456 | 1.053× [1.043, 1.061] |
| mq-255 | 0.542 | 0.541 | 1.002× [0.981, 1.010] |

The standard ARM64, Rust and C++ World controls execute 32 updates. Clust already collapses the recurrence to one pass. For the [matched comparison](symbolic-schedule.json), both programs use the collapsed recurrence. The control replaces only the inner arithmetic with a [handwritten ARM64 routine](../../../universality/semantic_world.s) and preserves Clust's guards, allocation, copy and cleanup. Over 20 pairs the handwritten version retained a small lead.

| Input | V3, µs | Control, µs | V3 throughput [95%] |
| --- | ---: | ---: | ---: |
| world | 6.163 | 5.930 | 0.975× [0.963, 0.977] |
| world-tail | 6.215 | 6.062 | 0.975× [0.969, 0.983] |

## Typed reads and reductions

The [typed program](../../../universality/observations.cl) builds three arrays and calls six readers, including a signed predicate, a nested descriptor, a two-element stride, a branch, a nested loop with an early exit, and sums over words and a nested unsigned field. An [independent Python model](../../../universality/observations.py) checked 792 inputs per selector and a diagnostic V3 build with both guard thresholds reduced to 16. The inputs include empty arrays, boundary lengths, random bytes, zeroes and maximum values. The [allocator harness](symbolic-checks.json) matched U3 on the successful trace and all three injected fault modes. In this example each fault mode stopped at the first allocation.

The first timing used 4,097 input bytes and 20 rotating rounds of 256 calls. It includes construction, all readers, cleanup and Python call overhead. The last column summarizes [eight additional processes](symbolic-trials.json), each using the same protocol. The range is the minimum and maximum of their eight paired estimates.

| Stage | Reads proved | Fast sums | First run, µs | First vs U3 [95%] | Median of repeats vs U3 [range] |
| --- | ---: | ---: | ---: | ---: | ---: |
| [U3](observations-u3.json) | 0 | 0 | 20.212 | 1.000× [1.000, 1.000] | 1.000× [1.000, 1.000] |
| [V0](observations-v0.json) | 3 | 0 | 20.149 | 1.003× [1.002, 1.004] | 1.003× [0.992, 1.007] |
| [V1](observations-v1.json) | 4 | 0 | 20.162 | 1.002× [1.001, 1.003] | 0.999× [0.993, 1.007] |
| [V2](observations-v2.json) | 8 | 0 | 18.427 | 1.099× [1.096, 1.099] | 1.042× [1.034, 1.086] |
| [V3](observations-v3.json) | 8 | 2 | 19.732 | 1.025× [1.022, 1.026] | 1.134× [1.015, 1.138] |

The first run put V3 behind V2. On repeat V3 was faster than V2 in six processes and slower in two. V3 throughput relative to U3 ranged from 1.015× to 1.138×. A narrow interval within one process understates that variation. Keep the two schedules selectable.

A [separate cost check](symbolic-cost.json) forced the unwanted V3 guards to zero in diagnostic copies, leaving the checked loops reachable. The ratios below use V2 on each size. Each cell covers the whole program including setup. The changed code can also alter inlining and layout. These differences do not isolate the cost of a single machine instruction.

| Elements | V2, µs | Both disabled | Words only | Rows only | Both enabled (V3) |
| --- | ---: | ---: | ---: | ---: | ---: |
| 31 | 0.730 | 0.981× | 1.025× | 0.959× | 1.005× |
| 257 | 2.190 | 0.995× | 0.970× | 0.955× | 1.041× |
| 4097 | 18.284 | 0.997× | 1.030× | 0.923× | 1.080× |
| 65537 | 367.453 | 0.992× | 0.917× | 0.901× | 1.060× |

## Compiler and correctness controls

[Application emission](symbolic-compile.json) rotates eight modes for 16 measured rounds and checks every output hash. S6 and U3 use frozen CLIs in this test. The [full compiler check](symbolic-self.json) uses the branch release CLI for every selector except frozen PURO and stages the same 154 files. Its one sample per mode is exploratory. Both measurements stop after LLVM emission and exclude native optimization and linking.

| Mode | Five exports, ms | Peak MiB | Compiler, s | Peak MiB | Compiler IR bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| Frozen PURO | 29.872 | 17.97 | 20.221 | 1,954.7 | 210,831,113 |
| Branch default | 31.316 | 20.28 | 21.539 | 2,435.6 | 210,831,113 |
| S6 | 30.914 | 19.98 | — | — | — |
| U3 | 31.233 | 20.12 | 21.557 | 2,428.5 | 210,831,113 |
| V0 | 31.819 | 20.37 | 21.485 | 2,421.8 | 210,829,408 |
| V1 | 31.672 | 20.36 | 21.660 | 2,421.6 | 210,823,726 |
| V2 | 31.630 | 20.34 | 21.807 | 2,425.9 | 210,820,421 |
| V3 | 31.598 | 20.33 | 22.025 | 2,429.8 | 210,820,421 |

V3 took about 0.9% longer than the branch default on the five-export module. The branch default already costs more than the frozen PURO executable. The bootstrap build detected the changed compiler IR and skipped the pinned rounded P8, P10 and P11 specializations. The absolute cost difference includes the compiler build configuration.

- The [68-source replay](symbolic-parity.json) preserved all acceptance decisions and diagnostics, including four rejections. Default and S0 reproduced frozen PURO byte for byte. U3 had no changed applications. V0–V3 changed only [runtime_dot.cl](../../../bench/runtime_dot.cl) and the [Todo server](../../../todo/clust/main.cl).
- [Execution checks](symbolic-replay.json) compared U3 and all V stages. The dot-product generator overflows before the loop under checked arithmetic. A bounded variant preserved the sum body, returned the expected sums on equal and longer second arrays, and kept the bounds fault for a shorter second array. The Todo server returned identical output on 14 pipelined requests through standard I/O, including invalid JSON and deleted IDs.
- The [release CLI](symbolic-checks.json) reproduced 14 application modules, five typed modules and one lowered-guard diagnostic. A [compiler rebuilt from the V3 self-emission](symbolic-bootstrap.json) reproduced all 14 application hashes and five original typed hashes. Its object was compiled with `-O0` for this output check.
- [CLI tests](../../../../cli/tests/commands/semantic.rs) cover changed indices, unrelated fields, unguarded incoming paths, effects, incorrect recurrences, wrapping arithmetic, generics, booleans and floating-point reads. An offset matrix checks all 128 combinations of four guard offsets, four read offsets, two operand orders, two inequalities and two branch directions. Exactly 64 are proved. A nested array of records with owned enum payloads retains its destructor trace both on return and on a failing assertion. Broader algebra for signed or floating-point values, arbitrary mutations and general loop equivalence remain outside these proofs.

## Measurement protocol

Collected on macOS 26.6.2 arm64 with Apple Clang 21.0.0, rustc 1.100.0 and Python 3.9.6. The baseline uses checked PURO from `8eb6aeb`, S6 uses `15be012`, and the U3 release matches [the preceding archive](../universal/universal-checks.json). The V stages used separate development compiler executables. The release CLI subsequently reproduced the measured IR. Each Clust application uses release LLVM emission with overflow checks enabled, followed by `clang -O3 -mcpu=native`. Compiler development timings are excluded from application throughput.

The [runner](../../../universality/symbolic.py) checked 1,040 oracle cases per build and validated timed outputs. After warm-up it rotated seven implementations for 21 rounds per primary case and 14 per variation. Each of the eight series has 1,225 process observations, for 9,800 in total. The [intervals](../../../universality/report.py) use 5,000 paired bootstrap resamples. They quantify within-series variation and carry no correction for comparisons across fixtures. Small differences between unchanged modules should be treated cautiously.
