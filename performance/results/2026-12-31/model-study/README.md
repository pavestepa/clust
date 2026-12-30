# Generalizing PURO model plans

31 December 2026 · [Plan and limits](../../../../docs/native-compiler-checkpoints.md#generalizing-model-plans-through-lira-seal-and-arco)

**U12 removed the temporary vector allocations in two independent
programs.** The class-based ClustMQ and ClustLog workloads gained 84.5%
and 128.8% in paired throughput over U11. Per invocation the vector
allocation count fell from 64 and 46,756 respectively to zero. This
covers the observed input distributions. The original, already optimized
kernel module was byte-identical across all five Clust configurations.
The class versions remain slower than the original specialized kernels.

**Todo retained most of the benefit of M10.** In a separate 240-round
check U13 gained 18.20% over default PURO and lost 0.67% against M10.
All four model configurations made 33 vector heap allocation calls.
The gap to the flat source with the same compiler options was 3.86%
with a 95% interval from 3.46% to 4.41%. The 1–3% target remains open.
The gap to the original flat PURO control was 0.19%, including zero in
the interval.

**Reading this report after promotion.** The current native default is
[U13](../../../../docs/native-compiler-checkpoints.md#puro-model-default-31-december-2026).
The columns labeled PURO and default PURO in this historical run refer to
the pre-model control, now selected by `CLUST_PURO_MODELS=0`. The archived
hashes and raw measurements describe the executables at measurement time.

## What changed at each level

- **U11, M1–M5.** LIRA records operation families before COLI and SEAL
  checks them on physical MIR. PURO can copy integer vectors with the
  correct byte extent, guard scalar stores and borrow typed field views.
  ARCO accounts for alignment when narrowing a private mask. The Table
  layout changed. This step produced no repeatable throughput gain on
  these model inputs. The Todo IR matched M10.
- **U12, M6–M7.** Separate field summaries and a shared stack budget
  permit scoped storage for the message, log record and two world columns.
  The large world columns still spilled to the heap. Two allocations
  remained and the throughput interval crossed zero. The compiler graph
  uses two element types. Its mixed storage stayed on the regular path.
- **U13, M8–M10.** The compiler follows forwarding wrappers, verifies
  decimal writers of different unsigned widths and can select a persistent
  byte slab without a local lease. These additional cases fired in
  [the general fixture](../../../../cli/tests/fixtures/puro_general.cl) and
  [the persistent fixture](../../../../cli/tests/fixtures/puro_persistent.cl).
  All four benchmark sources produced the same IR at U12 and U13.
  No additional throughput gain can be attributed to U13 here.

## Independent Todo checks

The [confirmation](confirmation.json) rotates six existing Clust binaries
over 240 measured rounds and reverses the order every six rounds. The
input, binaries and response digest match the stage comparison.

| Control | Median requests/s | U13 paired throughput vs control | 95% interval |
| --- | ---: | ---: | ---: |
| U13 | 2,600,098 | — | — |
| Default PURO | 2,206,901 | +18.20% | +17.63% to +18.85% |
| M10 | 2,603,376 | −0.67% | −1.13% to −0.19% |
| U12 | 2,611,879 | −0.13% | −0.76% to +0.25% |
| Flat PURO | 2,608,309 | −0.19% | −0.88% to +0.35% |
| Flat U13 | 2,715,339 | −3.86% | −4.41% to −3.46% |

The [adapter check](buffered.json) repeats the Todo comparison with ten
binaries over 40 rounds, or four complete rotations. The
standard Hyper control uses Tokio stdin/stdout. The extra build reads the
whole input into memory and writes all replies together. It retains
Hyper HTTP/1, the same Rust handler, store, validation, JSON and runtime.
Both timers include startup, input and output. The buffered build uses
more memory. Clust and C++ use 16 KiB transport buffers. The standalone
assembly program accepts the trusted canonical stream only.

| Adapter check | Median requests/s |
| --- | ---: |
| Rust Hyper, Tokio stdio | 47,856 |
| Rust Hyper, whole stream buffered | 533,544 |
| Clust U13 | 2,566,965 |
| C++20 | 2,399,337 |
| ARM64 | 2,301,192 |

Changing the adapter alone raised Hyper throughput by 11.10× in paired
rounds. The standard Hyper column in the main tables includes that cost.
These results compare the tested executables and I/O paths. They cannot
establish a language speed ratio or predict concurrent network throughput.

## Todo collection replay

Median throughput in requests per second. Each replay contains 20,992 HTTP requests. Flat PURO uses the frozen compiler. Flat same uses the same model level as the candidate.

| Level | Candidate | PURO | M10 | Rust Hyper | C++20 | ARM64 | Flat PURO | Flat same |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| U11 | 2,756,325 | 2,315,289 | 2,787,050 | 47,920 | 2,409,596 | 2,382,240 | 2,740,955 | 2,859,775 |
| U12 | 2,785,624 | 2,330,405 | 2,780,305 | 47,939 | 2,421,735 | 2,408,479 | 2,768,708 | 2,870,987 |
| U13 | 2,692,742 | 2,230,255 | 2,625,306 | 47,817 | 2,374,051 | 2,400,732 | 2,683,405 | 2,814,774 |

Each triple gives the median paired throughput difference, then the lower and upper limits of a 95% bootstrap interval. Positive favors the candidate.

| Level | vs PURO | vs M10 | vs previous | vs flat PURO | vs flat same |
| --- | ---: | ---: | ---: | ---: | ---: |
| U11 | +19.43% / +18.18% / +20.00% | -0.47% / -1.14% / +0.66% | -0.47% / -1.14% / +0.66% | +0.59% / -0.37% / +1.40% | -2.93% / -3.76% / -2.27% |
| U12 | +18.57% / +17.90% / +20.37% | +0.39% / -0.75% / +1.01% | +1.22% / -0.03% / +2.19% | +0.07% / -0.64% / +1.05% | -3.24% / -4.07% / -2.43% |
| U13 | +18.17% / +17.29% / +19.47% | -0.63% / -1.50% / +0.37% | -0.36% / -0.77% / +1.24% | -0.82% / -2.40% / -0.22% | -4.43% / -5.01% / -3.78% |

### Heap probes

| Todo | Vector allocation calls | Total requested bytes | Peak live bytes | Live at exit |
| --- | ---: | ---: | ---: | ---: |
| PURO | 40993 | 2266463 | 206509 | 0 |
| M10 | 33 | 338260 | 173312 | 0 |
| U11 | 33 | 338260 | 173312 | 0 |
| U12 | 33 | 338260 | 173312 | 0 |
| U13 | 33 | 338260 | 173312 | 0 |

## Five workloads

Median nanoseconds per complete invocation, lower is faster. Each final column reports paired throughput against the preceding level. U11 follows M10. The CSV files also contain intervals for every control.

### Original kernels

| Level and workload | Candidate | PURO | M10 | Rust | C++20 | ARM64 | vs previous |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| U11 · ClustKV | 1,057.4 | 1,055.6 | 1,054.1 | 980.4 | 888.2 | 886.2 | -0.25% |
| U11 · ClustMQ | 547.9 | 530.9 | 542.4 | 1,729.1 | 580.7 | 452.6 | +0.03% |
| U11 · ClustLog | 183,707.0 | 184,141.3 | 180,360.7 | 178,429.0 | 173,449.2 | 152,194.7 | -0.64% |
| U11 · ClustWorld | 5,570.1 | 5,548.4 | 5,546.6 | 147,889.5 | 131,577.8 | 132,099.4 | -0.85% |
| U11 · Compiler graph | 16,939.5 | 16,391.8 | 16,673.4 | 12,193.7 | 10,433.4 | 9,169.2 | -1.81% |
| U12 · ClustKV | 1,057.3 | 1,057.0 | 1,056.9 | 973.4 | 887.4 | 902.8 | +0.06% |
| U12 · ClustMQ | 549.6 | 552.6 | 550.6 | 1,759.6 | 596.5 | 467.9 | +0.03% |
| U12 · ClustLog | 188,517.6 | 189,960.3 | 187,869.1 | 185,495.5 | 177,620.5 | 155,240.9 | -0.40% |
| U12 · ClustWorld | 5,482.6 | 5,372.7 | 5,337.8 | 145,564.1 | 129,325.9 | 129,659.6 | -1.62% |
| U12 · Compiler graph | 17,369.1 | 16,883.3 | 16,941.6 | 12,229.6 | 10,535.0 | 9,232.3 | -1.84% |
| U13 · ClustKV | 1,074.9 | 1,072.5 | 1,080.7 | 998.1 | 875.6 | 937.1 | -0.22% |
| U13 · ClustMQ | 563.0 | 564.2 | 566.3 | 1,812.6 | 596.9 | 470.9 | +0.46% |
| U13 · ClustLog | 195,859.4 | 198,626.3 | 198,008.5 | 192,932.3 | 184,130.8 | 163,229.2 | -0.32% |
| U13 · ClustWorld | 5,528.3 | 5,526.6 | 5,694.2 | 149,727.1 | 132,131.3 | 133,225.0 | +0.58% |
| U13 · Compiler graph | 17,074.2 | 17,067.6 | 16,967.9 | 12,653.7 | 10,674.9 | 9,495.6 | +0.42% |

### Owning classes

| Level and workload | Candidate | PURO | M10 | Rust | C++20 | ARM64 | vs previous |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| U11 · ClustKV | 1,299.0 | 1,299.5 | 1,299.0 | 975.6 | 886.9 | 904.4 | -0.02% |
| U11 · ClustMQ | 3,848.8 | 3,837.4 | 3,849.6 | 1,742.9 | 582.7 | 438.1 | +0.17% |
| U11 · ClustLog | 1,474,707.5 | 1,471,457.5 | 1,474,367.2 | 184,195.3 | 170,993.1 | 155,707.5 | -0.15% |
| U11 · ClustWorld | 149,105.6 | 149,185.2 | 149,058.1 | 145,018.4 | 128,386.4 | 129,313.3 | -0.24% |
| U11 · Compiler graph | 16,349.9 | 16,538.0 | 16,441.3 | 12,185.2 | 10,465.9 | 9,031.2 | +0.43% |
| U12 · ClustKV | 1,298.2 | 1,300.0 | 1,300.0 | 976.0 | 888.7 | 895.1 | +0.15% |
| U12 · ClustMQ | 2,074.8 | 3,826.7 | 3,832.6 | 1,699.8 | 554.0 | 436.3 | +84.53% |
| U12 · ClustLog | 651,818.6 | 1,501,935.8 | 1,484,939.2 | 180,322.9 | 173,665.8 | 152,313.4 | +128.82% |
| U12 · ClustWorld | 148,822.3 | 149,077.6 | 149,433.6 | 144,864.1 | 128,501.8 | 129,384.8 | +0.26% |
| U12 · Compiler graph | 16,391.1 | 16,776.8 | 16,406.1 | 12,213.9 | 10,501.4 | 8,832.6 | +1.26% |
| U13 · ClustKV | 1,346.5 | 1,340.5 | 1,356.6 | 996.5 | 871.1 | 935.2 | +0.18% |
| U13 · ClustMQ | 2,137.1 | 3,929.8 | 3,921.6 | 1,778.8 | 587.5 | 467.2 | -0.13% |
| U13 · ClustLog | 664,367.2 | 1,510,916.6 | 1,511,814.2 | 185,952.2 | 177,770.8 | 158,335.9 | -0.36% |
| U13 · ClustWorld | 153,137.2 | 152,714.0 | 152,812.8 | 148,645.8 | 131,857.9 | 132,101.4 | +0.14% |
| U13 · Compiler graph | 16,603.1 | 16,451.9 | 16,891.6 | 12,442.2 | 10,633.8 | 9,258.8 | +0.46% |

### Paired throughput on model programs

Median / low / high in the same order as the Todo intervals.

| Workload | U11 vs M10 | U12 vs U11 | U13 vs U12 | U13 vs PURO |
| --- | ---: | ---: | ---: | ---: |
| ClustKV | -0.02% / -0.12% / +0.31% | +0.15% / -0.21% / +0.27% | +0.18% / -0.03% / +0.67% | -0.13% / -0.75% / +0.29% |
| ClustMQ | +0.17% / -0.93% / +0.87% | +84.53% / +83.27% / +87.15% | -0.13% / -0.48% / +0.26% | +82.96% / +81.71% / +85.60% |
| ClustLog | -0.15% / -0.54% / +0.33% | +128.82% / +126.89% / +130.66% | -0.36% / -0.60% / +0.64% | +127.31% / +125.75% / +128.16% |
| ClustWorld | -0.24% / -0.38% / +0.09% | +0.26% / -0.52% / +0.72% | +0.14% / -0.49% / +1.08% | +0.05% / -0.88% / +0.44% |
| Compiler graph | +0.43% / -0.63% / +3.24% | +1.26% / -1.14% / +3.38% | +0.46% / -1.10% / +2.14% | -0.71% / -2.39% / +1.82% |

### Vector allocation calls per model invocation

| Workload | PURO | M10 | U11 | U12 | U13 | U13 requested bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1 | 1 | 1 | 1 | 1 | 4096 |
| ClustMQ | 64 | 64 | 64 | 0 | 0 | 0 |
| ClustLog | 46756 | 46756 | 46756 | 0 | 0 | 0 |
| ClustWorld | 2 | 2 | 2 | 2 | 2 | 262144 |
| Compiler graph | 2 | 2 | 2 | 2 | 2 | 19170 |

### Identity checks

First twelve hex characters of each LLVM IR SHA-256. The build manifest contains full digests, including kernel object hashes and plan diagnostics. Matching IR excludes a compiler transformation as an explanation for timing differences between those cells.

| Source | PURO | M10 | U11 | U12 | U13 |
| --- | ---: | ---: | ---: | ---: | ---: |
| todo | `9322431916ac` | `2e6d9bbadb44` | `2e6d9bbadb44` | `fd51b6b49841` | `fd51b6b49841` |
| todo-flat | `a5eee39559d3` | `5608c00e81b2` | `5608c00e81b2` | `5608c00e81b2` | `5608c00e81b2` |
| kernel | `5f07bb6b9989` | `5f07bb6b9989` | `5f07bb6b9989` | `5f07bb6b9989` | `5f07bb6b9989` |
| model | `9979fba0729d` | `aa9713f68347` | `1a9f0e3e0bd9` | `7cfd79c92957` | `7cfd79c92957` |

## Protocol

All runs used macOS 26.6.2 on Apple Silicon, Apple clang version 21.0.0 (clang-2100.1.1.101) and rustc 1.100.0 (0ef1bc386 2026-11-09).
The frozen control used the checked native PURO defaults. M10 used the
same pre-change compiler. The release compiler emitted identical IR for
both reference levels on all four sources. Candidate builds used the
cumulative selector and the same release compiler. Each level was
measured with freshly timed controls and the preceding level.

The full [Todo source](../../../todo/objects/main.cl) uses the collection,
service, controller and serializer. A single process per replay reads the
same binary HTTP stream, including list, rename, delete and missing-item
responses. Timings include process startup, file I/O and buffered output.
Each run validates the entire response against the reference bytes or,
for the time-varying Hyper headers, checks status, content type and JSON
for every response. The Clust and [C++](../../../todo/objects/reference.cpp)
implementations share the C transport. Rust runs the existing Hyper program.
ARM64 uses the standalone handwritten direct program on this corpus.
This measures one stream and does not establish socket scaling or
conformance outside the replay.

The [five contracts](../../../universality/README.md#contracts) include a
traversal of a fixed 2,130-node compiler call graph. Inputs and independent
oracles are common to the [original](../../../universality/kernels.cl)
and [class-based](../../../universality/model_kernels.cl) sources. The
external kernels use their own representations for the same tasks and
the common Rust host. All kernel binaries passed 1,040
cases each. The timer wraps repeated calls on resident data. The driver
checks every result. Neither file loading nor graph construction is timed.

An untimed rotation precedes each experiment. Todo uses 48 or 54 measured
rounds per implementation. The kernels use 12 or 14. Order rotates so
each implementation occupies each position equally often. The ratio
uses reference time divided by candidate time within a round. Intervals
resample paired ratios 5,000 times with a fixed seed. They describe this
run and do not correct for multiple comparisons, autocorrelation or
different host conditions. The median of ratios can differ from a ratio
of reported medians. Samples include process peak RSS. Separate vector
probes exclude the stack, static slab, driver and allocator overhead.
All probes reported zero remaining live bytes.

[Reproduction](../../../universality/README.md#cumulative-model-study) ·
[Build manifest](build.json) · [U11 CSV](u11.csv) · [U12 CSV](u12.csv) ·
[U13 CSV](u13.csv) · [U11 samples](u11.json) · [U12 samples](u12.json) ·
[U13 samples](u13.json)

## Verification

Both compiler executables reported bootstrap P8+P9. The rebuild emitted
the existing IR review warning for rounded P8, P10 and P11. These
bootstrap specializations remain skipped. The reference IR equality
checks cover the default and M10 benchmark builds.

The 12 compiler-mode tests passed, including disabled and analysis-only
IR equality and execution of model fixtures at all 14 selector levels.
The ten portable study tests passed. AddressSanitizer and the undefined
behavior sanitizer covered general, collection and persistent fixtures at
U11–U13. The four-thread slot handoff passed the address and thread
sanitizer runs separately at M10 and U13. A separate generated boundary
check exercised signed and unsigned 8-, 16-, 32- and 64-bit snapshots and
all four unsigned writer widths. See the [compiler tests](../../../../cli/tests/compiler_modes.rs)
and [storage checks](../../../todo/objects/check_model_slots.py).
