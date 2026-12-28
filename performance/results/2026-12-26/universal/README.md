# Semantic analysis before COLI on Apple Silicon

[Design](../../../../docs/semantic-planning.md#conditional-analysis-before-coli) · [Checkpoints](../../../../docs/native-compiler-checkpoints.md#generalizing-semantic-planning-before-coli) · [Reproduction](../../../universality/README.md#conditional-analysis-before-coli)

## What changed

**The improvement is coverage.** On the original module all four U stages emit the exact LLVM IR of the frozen S6 compiler. On the [rewritten module](../../../universality/equivalent.cl), S6 misses three opportunities. U1 recovers the frame sum, U2 recovers the simulation and U3 recovers the record count through two helpers. KV and the compiler graph remain controls. The 68-source replay finds no additional changed applications, so these results do not establish broad coverage on unseen programs. PURO remains the default.

These are CPU kernels. KV processes a private table, MQ parses frames, Log counts matching records, World updates byte columns and the compiler experiment visits a frozen call graph in breadth-first order. The [contracts](../../../universality/README.md#contracts) define their observable results. No server, network or end-to-end compiler throughput is inferred from those timings.

## Stage comparisons

Each entry is the median of within-round reference time divided by candidate time. Higher than one favors the candidate. Object bytes cover all five exports together. Each CSV contains all five workloads, five additional inputs, all six implementations, process RSS and paired bootstrap intervals. The JSON files preserve the raw observations, compiler hashes and selected plans.

### Original module relative to checked PURO

| Stage | ClustKV | ClustMQ | ClustLog | ClustWorld | Compiler graph | Object bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [U0](u0.csv) · [samples](u0.json) | 1.002× | 1.125× | 3.050× | 30.884× | 0.986× | 13,584 |
| [U1](u1.csv) · [samples](u1.json) | 0.999× | 1.098× | 2.961× | 29.875× | 0.986× | 13,584 |
| [U2](u2.csv) · [samples](u2.json) | 0.998× | 1.095× | 3.011× | 30.116× | 1.000× | 13,584 |
| [U3](u3.csv) · [samples](u3.json) | 1.003× | 1.101× | 3.031× | 30.222× | 0.984× | 13,584 |

U0 already has the S6 schedules. The compiler moves conditional discovery ahead of return and loan inference, then rechecks each candidate. U1–U3 do not change the original generated module. Small differences among those timings are variation in measurements of the same code. The comparison to PURO includes the gains and losses of S1–S6.

### Equivalent module relative to the frozen S6 compiler

| Stage | ClustKV | ClustMQ | ClustLog | ClustWorld | Compiler graph | Object bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [U0](alt-u0.csv) · [samples](alt-u0.json) | 1.000× | 1.001× | 1.000× | 1.000× | 0.985× | 12,528 |
| [U1](alt-u1.csv) · [samples](alt-u1.json) | 1.001× | 3.302× | 0.999× | 1.001× | 0.989× | 12,784 |
| [U2](alt-u2.csv) · [samples](alt-u2.json) | 1.000× | 3.309× | 1.003× | 31.263× | 0.983× | 13,528 |
| [U3](alt-u3.csv) · [samples](alt-u3.json) | 1.000× | 3.356× | 2.990× | 30.072× | 0.991× | 13,688 |

The alternative MQ helper caches the length, reverses the comparison, names the element and swaps operands. World reads velocity first and materializes intermediate values, including the weight. Log inserts two direct calls between the record wrapper and its predicate. Both Clust baselines are compiled again from that source. The control programs in the other languages are unchanged. These deliberately constructed source variants are tests of the proof rules.

### U3 against all implementations

Median microseconds per invocation, lower is better. The first table uses the original source.

| Workload | U3 | PURO | S6 | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.337 | 1.337 | 1.337 | 1.014 | 0.874 | 0.934 |
| ClustMQ | 0.555 | 0.614 | 0.553 | 1.789 | 0.591 | 0.465 |
| ClustLog | 188.369 | 572.064 | 189.968 | 186.554 | 177.822 | 157.605 |
| ClustWorld | 5.516 | 166.944 | 5.353 | 147.760 | 131.177 | 131.561 |
| Compiler graph | 16.989 | 16.620 | 17.518 | 12.427 | 10.225 | 9.309 |

The second table uses the rewritten source. In particular, the larger MQ ratio against S6 comes from the high cost of the unfused helper in that source. Compare absolute times across tables to see the recovered performance.

| Workload | U3 | PURO | S6 | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.338 | 1.338 | 1.338 | 0.992 | 0.920 | 0.962 |
| ClustMQ | 0.565 | 1.866 | 1.862 | 1.790 | 0.602 | 0.472 |
| ClustLog | 195.390 | 579.602 | 579.495 | 191.583 | 182.662 | 161.567 |
| ClustWorld | 5.594 | 166.561 | 166.948 | 148.784 | 131.562 | 131.915 |
| Compiler graph | 17.122 | 17.066 | 16.862 | 12.478 | 10.307 | 9.448 |

The paired U3 throughput ratios against S6 on the rewritten module have the following intervals.

| Workload | U3 / S6 | Lower 95% | Upper 95% |
| --- | ---: | ---: | ---: |
| ClustKV | 1.000× | 0.998× | 1.003× |
| ClustMQ | 3.356× | 3.252× | 3.372× |
| ClustLog | 2.990× | 2.964× | 3.031× |
| ClustWorld | 30.072× | 29.385× | 30.269× |
| Compiler graph | 0.991× | 0.956× | 1.026× |

### Additional inputs

Each entry compares U3 to the indicated control on the same module. The short-message loss on the original source is already present in S6. KV and graph show no consistent gain. A high frequency of candidate bytes limits the benefit of scanning for the first byte in Log.

| Fixture | Original / PURO | Original / S6 | Alternate / PURO | Alternate / S6 |
| --- | ---: | ---: | ---: | ---: |
| mq-7 | 0.956× | 0.988× | 1.057× | 1.045× |
| mq-255 | 1.204× | 1.012× | 9.339× | 9.320× |
| world-tail | 31.932× | 1.002× | 30.537× | 30.629× |
| kv-large | 1.028× | 1.025× | 0.964× | 0.986× |
| logs-noise | 1.046× | 0.985× | 1.060× | 1.057× |

## Same algorithm on ARM64

The standard World references execute 32 steps. The compiled closed form computes the same final state in a single traversal. A [separate comparison](universal-schedule.json) substitutes the [handwritten closed form](../../../universality/semantic_world.s) into the alternate U3 module. It retains the original Clust wrapper, input copy, guard, fallback and cleanup. An external call and code placement can still affect the comparison. Both objects passed 1,040 examples before 20 paired rounds per input.

| Input | U3 µs | ARM64 µs | U3 / ARM64 | 95% interval |
| --- | ---: | ---: | ---: | ---: |
| world | 5.337 | 5.167 | 0.972× | 0.957–0.982 |
| world-tail | 5.410 | 5.237 | 0.970× | 0.951–0.985 |

On the main fixture U3 delivers 97.2% of the matched handwritten throughput. The large improvement over the step-by-step control comes primarily from composing the updates.

## Repeated queries outside the five rankings

The [supplemental program](../../../universality/universal_checks.py) places two forwarding functions before the alternate byte sum. After each of 1,024 writes it observes a private table of 4,096 bytes. U2 can vectorize the scan. U3 proves the observer and maintains the sum from the previous and replacement bytes. Over 12 alternating rounds the medians were 84.513 µs at U2 and 0.906 µs at U3. This case has a repeated full-table query that the standard KV workload lacks.

## Compiler cost

[Fourteen measured rotations](universal-compile.json) check the IR digest after each release CLI invocation on the original five-export module. The wall time includes process startup and LLVM text emission. It excludes Clang and linking. On this branch U3 changes the median by +0.583 ms and peak RSS by +0.156 MiB relative to the same executable with the selector unset.

| Release CLI | Median ms | Peak RSS MiB |
| --- | ---: | ---: |
| Frozen PURO | 30.996 | 18.031 |
| Branch default | 31.743 | 20.055 |
| Frozen S6 | 31.860 | 20.008 |
| U0 | 32.254 | 20.102 |
| U1 | 32.307 | 20.141 |
| U2 | 32.154 | 20.102 |
| U3 | 32.326 | 20.211 |

[Full compiler emission](universal-self.json) uses the same staged compiler sources for all modes. The S6 row here uses this branch's S6 selector. The [two additional pairs](self-pairs.json) run U3, default, default, U3 with the same staged input and flags. All emitted modules have the same digest. The small number of observations only supports a diagnostic comparison.

| Compiler mode | Runs | Median seconds | Median peak RSS MiB |
| --- | ---: | ---: | ---: |
| Frozen PURO | 1 | 20.789 | 1949.6 |
| Branch default | 3 | 20.834 | 2397.0 |
| Branch S6 | 1 | 20.967 | 2401.7 |
| U0 | 1 | 20.938 | 2391.5 |
| U1 | 1 | 20.922 | 2397.6 |
| U2 | 1 | 20.926 | 2406.4 |
| U3 | 3 | 21.056 | 2571.2 |

Compared with the branch default, U3 changed median self-emission time by +1.1% and median peak RSS by +174.2 MiB. U3 peaks ranged from 2,392 to 2,579 MiB and the branch default ranged from 2,371 to 2,398 MiB. The cause of the higher U3 peaks remains open. The original PURO executable was built with rounded P8, P9, P10 and P11. The bootstrap guard detects a changed compiler module and keeps P8 and P9 on this branch. The memory difference between the frozen binary and the branch default therefore cannot be attributed solely to the U analysis. No bootstrap safety checks were relaxed.

## Verification and method

- The frozen checked PURO control at `8eb6aeb` matches the archived T1–T4 binary. S6 is pinned to `15be012`. Development compilers emitted checked release application IR after each stage. The release CLI subsequently reproduced the IR of all eight measured modules byte for byte, including the recheck with final return views. Both default and S6 outputs also match the frozen compiler for both sources.
- The application builds use Apple Clang 21 with `-O3 -mcpu=native`, Rust 1.100 with native CPU and checked arithmetic, unsigned C++20 and handwritten Darwin AArch64. Development drivers used Clang at `-O0`. The two Clust controls and the three external controls ran alongside each candidate. Each binary passed 1,040 independent examples before timing.
- The harness warms up, rotates order and verifies every timed result. Each series has 18 measured rounds on the main inputs and 12 on the additional inputs. Eight series give 7,200 process observations. The intervals use 5,000 deterministic paired bootstrap resamples within each case. They are descriptive and have no multiple-comparison adjustment.
- [Program replay](universal-parity.json) covers 64 accepted and four rejected inputs. Default, S0, S6 and U0–U3 retain all IR and diagnostics on that corpus. [Command tests](../../../../cli/tests/commands/semantic.rs) cover an invalid live loan, modified guards and seeds, extra writes, assertions, cycles, chain depth and modified return values.
- [Release controls](universal-checks.json) include 528 standalone sums, 700 additional results with varied constants and table lifetimes, plus 1,040 cases with the two guard thresholds lowered in a diagnostic object. The allocation probe compares calls, cleanup, status and diagnostic hashes in four failure modes each for the alternate World and the repeated table. Guard changes and allocator substitutions are confined to test objects.
