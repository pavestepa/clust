# Five native PURO transformations on Apple Silicon

26 December 2026 · [Current plan](../../../../docs/native-compiler-checkpoints.md#five-compiler-transformations) · [Reproduce](../../../universality/README.md#native-compiler-trials) · [All 66 comparisons](comparison.csv) · [Joint run](trial-t1-t2-t3-t4-t5.csv) · [Repeat](recheck.csv)

**The checked byte sum accounts for most of the MQ gain.** For the combined
build, throughput increased 3.08× on MQ, 1.32× on World and 1.61× on the
compiler graph. KV gained 1.4%. Log stayed within run-to-run variation.
This first series ran with all five rules opt-in. See the [subsequent
T1–T4 selection](../puro-default/README.md) for the shipping configuration.
The independent tests show several regressions
outside the targeted loops. These results cover a workload per project and
two shared transport paths. They cannot establish whole-application speedups.

## Combined run

Median microseconds per invocation. Smaller is faster. The last column
reports the median of within-round throughput ratios to the frozen PURO
executable with a 95% paired bootstrap interval. Rounding and pairing can
make this differ from dividing the displayed times.

| Workload | PURO | All five | Rust | C++20 | Handwritten ARM64 | All five / PURO |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV, 1,024 commands | 1.321 | 1.306 | 0.977 | 0.864 | 0.935 | 1.014 [1.008, 1.022] |
| ClustMQ, 256 frames | 1.849 | 0.588 | 1.765 | 0.579 | 0.445 | 3.080 [2.990, 3.191] |
| ClustLog, 4 MiB | 554.88 | 558.77 | 184.67 | 172.86 | 154.01 | 0.998 [0.973, 1.005] |
| ClustWorld, 131,072 entities × 32 ticks | 218.70 | 165.41 | 145.89 | 128.61 | 129.45 | 1.318 [1.315, 1.324] |
| Compiler, packed call graph traversal | 25.605 | 15.989 | 12.383 | 10.304 | 8.846 | 1.605 [1.579, 1.634] |
| KV over 32 Unix socket pairs | 2.801 | 2.758 | 2.492 | 2.343 | 2.413 | 1.015 [0.999, 1.022] |
| MQ across a bounded queue | 2.651 | 1.028 | 2.540 | 0.959 | 0.869 | 2.559 [2.542, 2.622] |

On ordinary MQ frames the ratio to C++ was 0.972 [0.935, 1.009], and
the ratio to ARM64 was 0.753. On the fixed 255-byte distribution the
combined kernel took 0.672 µs versus 0.749 for handwritten ARM64. That
specific result depends on the reduction and frame sizes. The normal mix
and transport tests still favor the assembly implementation. Both transport
cases use the [same Rust driver](../../../universality/driver.rs) and report
amortized time per batch. Only the hot kernels differ.

## What each rule changed

Ratios of throughput to the same frozen PURO binary. Each row has its own
controls measured in serial rotation. Follow the row links for
all implementations, CPU consumption and peak process RSS. The
[comparison CSV](comparison.csv) gives per-trial times, paired ratios and
intervals against PURO, Rust, C++ and ARM64 for every workload and stress case.

| Rule | KV | MQ | Log | World | Compiler graph |
| --- | ---: | ---: | ---: | ---: | ---: |
| [T1 bounded reduction](trial-t1.csv) | 0.998 | 2.981 | 0.987 | 1.000 | 0.993 |
| [T2 byte capacity](trial-t2.csv) | 1.000 | 0.987 | 0.999 | 1.308 | 0.995 |
| [T3 SIMD with T1 proof](trial-t3.csv) | 0.999 | 3.107 | 1.000 | 0.999 | 0.985 |
| [T4 packed fields](trial-t4.csv) | 1.001 | 0.994 | 1.007 | 1.000 | 1.567 |
| [T5 scoped byte region](trial-t5.csv) | 1.016 | 0.995 | 1.001 | 0.999 | 0.994 |

Median microseconds on the directly affected workload in each series.

| Trial | PURO | Trial | Rust | C++20 | Handwritten ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: |
| T1, MQ | 1.840 | 0.619 | 1.708 | 0.582 | 0.459 |
| T2, World | 216.21 | 165.27 | 144.74 | 128.55 | 129.35 |
| T3, MQ | 1.921 | 0.615 | 1.789 | 0.597 | 0.469 |
| T4, compiler graph | 25.754 | 16.476 | 12.408 | 10.338 | 9.319 |
| T5, KV | 1.330 | 1.308 | 0.975 | 0.867 | 0.921 |

### Evidence and limits

- **T1** recognizes a closed, unit-stride byte sum over an immutable vector or validated view. A zero start, zero seed and length at most `floor(UINT64_MAX / 255)` bound all partial sums. Other cases follow the checked path. The weighted outer sum retains its own checks. Keep as the strongest MQ candidate.
- **T2** recognizes a validated first `appendRange` into an empty byte vector. It requests the same power-of-two capacity as repeated pushes, capped at 64 MiB for speculation. Allocation failure returns to the ordinary growth path. World went from 16 requests totaling 262,140 bytes to one of 131,072 bytes with the same peak payload. World with 131,073 entities also gained 1.29×. Review indirect slowdowns before rollout.
- **T3** lowers complete 16-byte chunks to a widening reduction with a scalar tail. Clang emitted `uaddlv.16b`. Relative to T1 in the same rounds it gained 2.2% on regular frames, 3.3% on seven-byte frames and 83.2% on 255-byte frames. The seven-byte case executes the scalar tail. The handoff ratio was 0.996 [0.993, 1.001]. Keep the long-frame result and revisit the cost model for short messages.
- **T4** proves the complete lane set, offset and coefficient of a 2-, 4- or 8-byte little-endian decoder on ARM64. It guards before multiplying the record index and uses a single unaligned load only for a complete field. Invalid records follow the original path. This optimizes access to an existing packed representation. It does not convert arbitrary graphs to CSR. Review the isolated long-frame regression.
- **T5** moves a single private, zero-filled byte vector of at most 4,096 bytes into a stack region with LLVM lifetime markers. The ordinary owner stays empty. The allocation probe went from one 4,096-byte request to zero. A 65,536-command KV batch showed no reliable speedup. Revisit stack cost and persistent tables before generalizing to arenas.
- **Log** uses a line-by-line search. The other implementations search for candidates. No new rule substitutes that algorithm. A [previous source experiment](../puro-universality/README.md#algorithm-and-storage-choices) showed an opportunity, but skipping lines requires an independent proof of effects and errors.

### Regressions retained for review

In the first series T2 and T4 reduced throughput on fixed 255-byte frames
by 7.5% and 4.7%. A [24-round repeat](recheck.json) of the same binaries
found ratios of 0.953 [0.932, 0.986] and 0.955 [0.935, 0.986]. The MQ assembly
body matched the baseline after normalizing local label numbers. Binary
layout is a hypothesis. The repeat alone cannot identify the cause. The
handoff ratios for T2 and T4 were 0.981 and 0.991. T5 repeated at 1.014 on
KV and 1.017 over sockets. The initial 2.1% T5 handoff loss was inconclusive
on repeat. Small shifts in untouched kernels, including the T3 graph loss,
remain in the archived data. All measured regressions remain available for review.

In a further [layout check](layout.csv), the original MQ entry addresses
modulo 64 were 20, 60 and 32 for PURO, T2 and T4. Nine new builds placed
each variant at all three offsets. Each passed 688 oracle checks. The
original T2 and T4 binaries again lost 6.3% and 6.0% on long frames.
Within each reassembled variant, every paired interval comparing offsets
60 and 32 to 20 included one. Padding also affects the placement of
neighboring code. The [768 additional observations](layout.json) do not
establish an entry alignment cause. Avoid a compiler-wide alignment rule.

## Reproducibility

The series used macOS 26.6.2 arm64, Apple Clang 21.0.0, Rust 1.100.0,
native CPU optimization and checked arithmetic for Clust and Rust. C++ and
ARM64 use unsigned arithmetic. All timed inputs fit. Each Clust variant
used the same [application source](../../../universality/kernels.cl).
The planner matched data flow and trusted primitives without application
names or post-emission patches. Reallocation probes ran outside timed code.

Six independent series used 11 workloads, one discarded warm-up and 12 or
14 balanced rounds per workload. The repeat added five cases over 24 rounds
for 6,284 measured process samples in total. Every candidate passed 688
model comparisons. These exploratory intervals use 5,000 deterministic
paired resamples on one machine without multiple-testing correction.
The [original graph](graph.bin.gz) preserves 2,130 vertices and 15,312 edges.
New compiler builds change the graph, so the protocol supports exact replay.

The [release check](release-check.json) records IR and object hashes for
the disabled control and each variant. The combined object grew from
11,976 to 12,464 bytes. The JSON files beside each CSV contain the raw
samples, input hashes, executable hashes and vector probes. Use the
[measurement protocol](../../../universality/README.md#native-compiler-trials)
to regenerate the comparison table.

## Compilation cost

The [serial compilation run](compilation.json) measured the time from
process startup to checked release IR for all five kernels in one module.
It used 16 balanced rounds per variant, verified the output after each
invocation and excluded Clang and linking. There was no clear time penalty
for enabling the combined rules. The paired throughput ratio against the
rebuilt default was 0.998 [0.995, 1.007].

| Compiler or rules | Median time, ms | Median peak RSS, MiB |
| --- | ---: | ---: |
| Original PURO | 29.568 | 17.898 |
| Rebuilt default | 29.595 | 18.148 |
| T1 | 29.479 | 18.156 |
| T2 | 29.391 | 18.141 |
| T3 | 29.472 | 18.141 |
| T4 | 29.441 | 18.078 |
| T5 | 29.491 | 18.148 |
| All five | 29.496 | 18.125 |

## Coverage beyond the timed kernels

The [default emission check](default-emission.json) compared the release
compiler with the original PURO binary on 68 repository programs. With
overflow checks both enabled and disabled, 64 LLVM modules and four
unsupported-program diagnostics matched byte for byte. Enabling all five
trials for checked compilation preserved acceptance. The [coverage
check](release-check.json) found changed IR only for LogQuery, its retention
case and Todo. All three emitted T2 for the shared byte append function.
Emission alone says nothing about how often its growth branch executes.

Emitting the entire staged compiler with the old driver, the rebuilt
driver without bootstrap specializations, an audited specialized build and
the release driver with all five trials gave identical 200,595,805-byte
modules. None of the five rules matched the full compiler. The T4 gain
above applies to the packed traversal kernel only.

The reviewed bootstrap module retained the Node, Block, Builder and Span
layouts, the 51,188 ownership mask, the P8, P10 and P11 control flow and
the cleanup targets. The graph drop and reconstruction helpers were
renumbered to `clust.f3940` and `clust.f1088`. Both matched their original
bodies after symbol renumbering. The C audits reported 3,544 matches out
of 3,922 P10 checks and 3,546 reuse decisions out of 3,922 P11 checks.
These are independent counters. Their totals must not be added.


The full release CLI suite passed 191 command tests and six compiler-mode
tests. The first run exposed a missing embedded module in the Rust backend.
Its standalone generator now includes the framed readiness driver and its
scanner, which restored five async tests. The seven [trial tests](../../../../cli/tests/commands/puro_trials.rs)
cover checked overflow, strides and SIMD tails, invalid selections, capacity,
allocation failure, truncation and region lifetime. The ten [benchmark
tests](../../../universality/test_study.py) also passed. This measurement phase left native optimizer and scheduler defaults unchanged.
