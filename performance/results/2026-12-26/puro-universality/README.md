# PURO beyond Todo on Darwin arm64

26 December 2026 · [Current decisions](../../../../docs/native-compiler-checkpoints.md#puro-across-five-workloads) · [Protocol and sources](../../../universality/README.md) · [Main CSV](summary.csv) · [Follow-up CSV](followup.csv)

**Borrowed byte ranges transfer to both log scanning and message processing.**
Both kernels eliminate temporary vectors. The throughput benefit survives
file reads and a bounded queue. The dense table benefits mainly on short
batches. The world update and compiler traversal still have large gaps to
the external references. No runtime or compiler default changed.

## One kernel per project

Median microseconds per invocation, lower is better. The last column gives
the median paired PURO/off throughput ratio and a 95% bootstrap interval.
A ratio above one favors PURO. Native Clust and Rust use checked arithmetic.
C++ and assembly use native unsigned arithmetic. Each column includes the
specific algorithm and storage choices of that implementation.

| Invocation | Clust off | Clust PURO | Rust | C++20 | Handwritten ARM64 | PURO / off |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| KV, 1,024 commands | 2.381 | 1.322 | 0.988 | 0.895 | 0.938 | 1.799 [1.785, 1.806] |
| MQ, 256 frames | 11.498 | 1.895 | 1.780 | 0.596 | 0.465 | 6.066 [5.995, 6.093] |
| Log, 4 MiB | 10,917.45 | 573.93 | 187.55 | 180.12 | 157.66 | 19.012 [18.887, 19.261] |
| World, 131,072 entities × 32 ticks | 221.04 | 222.35 | 148.77 | 131.61 | 132.16 | 0.994 [0.989, 0.998] |
| Compiler graph, 15,312 edges | 26.69 | 25.94 | 12.52 | 10.49 | 9.44 | 1.027 [1.024, 1.033] |

The table shows the [repeat](samples.json). An [initial series](first-series.json)
with identical kernel binaries and data gave ratios of 1.797, 6.278, 19.209,
0.997 and 1.022 respectively. Its World interval included one. Treat the
small World change as a possible regression. Both series kept every sample.
A separate [follow-up](followup.json) tests source variants and other inputs.
The three series contain 756, 756 and 532 timed samples. All eleven executable
variants passed the same 688 independent model checks before timing.

## What survives transport

Throughput is higher when the value is larger. Socket and queue rates count
all input commands or frames, including unselected frames. Hosts, client
logic, request sizes and validation are identical within a row.

| Timed path | Unit | Clust off | Clust PURO | Rust | C++20 | ARM64 | PURO / off |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| KV, 32 Unix pairs | M commands/s | 232.44 | 347.56 | 394.02 | 408.23 | 406.48 | 1.492 [1.481, 1.506] |
| MQ, eight owned buffers | M frames/s | 18.19 | 93.02 | 97.27 | 263.80 | 285.92 | 5.143 [5.015, 5.191] |
| Log, 1 GiB file | GiB/s | 0.344 | 4.843 | 9.292 | 9.592 | 10.163 | 14.042 [13.720, 14.222] |

- **KV** uses the shared Rust kqueue owner. Enabling indexed persistent reads and prepared sends together raised throughput another 14.2% [12.1%, 14.9%] against the same fused owner with both options off. The effect also appeared with Rust, C++ and ARM64 handlers. This comparison isolates two host options together. It does not compare complete independent network stacks.
- **MQ** passes one 17,019-byte batch per transfer through bounded Rust channels. Reusing the owned box delivered 6.5% less throughput [−8.6%, −2.8%] than cloning it for PURO. Median process CPU per sample fell from 35.34 to 32.94 ms. Wall throughput and CPU cost favor different choices. Vary producer work, buffer size and queue depth before choosing a policy. This does not establish automatic ownership transfer between Clust tasks.
- **Log** checked 1,498,302 matching records among 11,970,342 in 256 separate blocks. The file may be cached. Direct search raised Clust throughput to 9.389 GiB/s. The paired direct/Rust ratio was 0.982 [0.963, 1.027]. With six rounds the ordering of those two builds is unresolved.

## What PURO removed

Separate instrumented runs redirect the vector allocator in Clust IR. Counts
include initial allocation and growth requests. Cumulative requested bytes
can exceed peak live payload because a temporary is dropped and reused many
times. All five kernels ended with zero live vector bytes in both builds.

| Kernel | Calls off → PURO | Requested bytes off → PURO | Peak payload bytes off → PURO |
| --- | ---: | ---: | ---: |
| KV | 1 → 1 | 4,096 → 4,096 | 4,096 → 4,096 |
| MQ | 323 → 0 | 10,632 → 0 | 128 → 0 |
| Log | 280,536 → 0 | 11,782,512 → 0 | 128 → 0 |
| World | 16 → 16 | 262,140 → 262,140 | 131,072 → 131,072 |
| Graph | 2 → 2 | 19,170 → 19,170 | 19,170 → 19,170 |

PURO reported read-only ranges and inlining for both `deliver` and
`logMatch`. The uninstrumented KV machine code used `calloc` in the
PURO build and a byte-at-a-time initialization loop after `malloc` in the
off build. Allocation count alone misses that difference. The archived CSV
files give process CPU and peak RSS separately.

## Hypotheses tested after the first series

These are isolated experiments. Each multiplier compares the named change
against ordinary checked PURO within its own rounds, except for KV where
the comparison is PURO/off. CPU times in the table are microseconds per
invocation. The external references in each row ran in those same rounds.

| Test | PURO | Variant | Rust | C++20 | ARM64 | Variant / PURO |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| MQ, local bound on payload sum | 1.880 | 0.622 | 1.756 | 0.599 | 0.460 | 2.966 [2.923, 3.079] |
| MQ, 255 maximal bytes per frame | 5.880 | 1.235 | 5.803 | 1.163 | 0.794 | 4.744 [4.590, 4.834] |
| Log, direct search | 573.93 | 191.99 | 187.55 | 180.12 | 157.66 | 2.989 [2.983, 3.044] |
| Log, frequent false candidates | 2,459.58 | 1,988.68 | 2,276.58 | 2,157.51 | 1,616.98 | 1.237 [1.196, 1.256] |
| World, reserve 131,072 positions | 219.48 | 167.05 | 146.92 | 130.25 | 131.09 | 1.318 [1.307, 1.329] |
| World, reserve 131,073 positions | 225.47 | 173.97 | 154.04 | 136.06 | 138.12 | 1.300 [1.291, 1.309] |
| Graph, read high byte first | 25.84 | 18.03 | 12.40 | 10.37 | 9.00 | 1.442 [1.415, 1.466] |

### KV initialization

The same 4,096-byte table is reset on every call. With 32 commands the paired
PURO/off throughput ratio was 13.315 [13.013, 13.689]. With 65,536 commands
it fell to 0.932 [0.869, 0.986]. The latter was a regression and showed high
variation. Larger batches change branch history and memory access patterns
as well as the fraction spent on initialization. A long-lived sparse store
needs its own test. Avoid projecting the short-batch gain onto it.

### Checked arithmetic in MQ

Reading a one-byte length bounds the message to 255 bytes. Adding unsigned
bytes to a zero accumulator bounds every intermediate result by 65,025. The
checked build retained an overflow branch on every byte. A manual change to
that one branch in a fingerprinted copy of the IR let Clang vectorize the
sum. The rest of the checks remained in place. The outer weighted total
cannot use this local proof. The result supports a future compiler rule
for bounded reductions, with a fallback whenever the proof fails.

For context, disabling overflow checks across the entire kernel brought
Clust to 0.548 µs and Rust to 0.545 µs in the repeat. Both wrapping builds are
diagnostics. The gap between checked and wrapping arithmetic makes it
important to keep both Rust baselines visible.

### Algorithm and storage choices

- **Log** uses the common line-by-line algorithm to isolate PURO. The external references use candidate search. The direct Clust source applies the same strategy with arithmetic checks still on. Increasing the number of literal E bytes from 5,933 to 199,043 without changing the 5,933 hits reduced the improvement. Both Clust strategies call `memchr` in optimized code. Reordering search needs a proof that skipped bytes cannot affect other fields, effects or errors.
- **World** already has NEON byte additions in both baseline builds. Reserving the exact capacity before copying into a mutable column reduced vector requests from 16 to one and cumulative requested bytes from 262,140 to 131,072. The generated initialization uses `memcpy`. The peak vector payload was unchanged. Test a fresh, non-escaping destination and preserve failure semantics before automating this.
- **Compiler graph** has 2,130 reachable vertices and 15,312 unique caller-callee pairs. Checking the highest offset first helps on prevalidated words. The emitted code still has byte loads. A general compiler rule must preserve the first failing access on invalid data. This result measures a packed traversal, with different storage from the compiler's live object graph.

## The full compiler as input

Both implementations of the Clust compiler processed the same staged package
of 139 files and 1,494,045 source bytes. The [eight emissions](self.json)
matched byte for byte within each optimizer mode. Each cell below gives the
first and second observations in order. The second round reversed the order
of the four configurations.

| Clust compiler implementation | PURO on input | Wall seconds | Process peak MiB | LLVM bytes |
| --- | --- | ---: | ---: | ---: |
| Native Clust | Off | 19.314 / 18.876 | 1,844.88 / 1,848.11 | 198,164,557 |
| Native Clust | On | 19.731 / 19.689 | 1,846.88 / 1,849.30 | 198,164,570 |
| Rust fallback | Off | 157.069 / 156.242 | 3,167.05 / 3,471.64 | 198,164,557 |
| Rust fallback | On | 157.987 / 156.999 | 3,340.78 / 2,900.47 | 198,164,570 |

Enabling PURO for the input increased the native compiler's elapsed time by
2.16% and 4.31% in these two pairs. The compiler executable stayed fixed.
This measures the cost of processing the package through LLVM emission,
including parsing, ownership analysis, planning and writing the IR. It
excludes native code generation and linking. Two rounds serve as a parity
and cost check. They cannot establish a stable speedup for a rebuilt compiler.
The Rust rows use Clust's fallback frontend. Neither C++ nor ARM64 implements
the entire compiler here.

The [line comparison](self-diff.json) explains the 13 extra bytes. The
optimized module adds `alwaysinline` to a single definition, `clust.f535`.
The corresponding PURO explanation accepts [the lexer predicate
`starts`](../../../../compiler/src/syntax/lexer.cl) with 56 call sites.
The explanatory runs reproduced the measured IR hashes. On this compiler
input, current target-level PURO has little effect on emitted IR. Existing
bootstrap specializations in the compiler binary are shared by both modes.
Future work should profile AST construction, graph storage and temporary
allocations directly in the compiler before changing them.

## Scope of the evidence

These measurements used macOS 26.6.2 arm64, Apple Clang 21.0.0, rustc 1.100.0
and Python 3.9.6. The working tree includes the synchronous read-only export
ABI and framed I/O experiments on top of `c9b00048`. The JSON records pin the
compiler, runtime, implementations, inputs, binaries and graph module by hash.
CPU affinity, frequency, thermals and filesystem cache were uncontrolled.

CPU cases use 14 rounds, or 16 with direct search. Transport uses ten and the
file uses six. Follow-up cases use ten or twelve. The intervals describe this
host and these inputs. Some data is deliberately repetitive, especially the
KV operation sequence. A fresh KV table, one subscriber, a literal predicate,
two packed component columns and a single graph traversal cover only parts of
their destination workloads. See the [next experiments](../../../../docs/native-compiler-checkpoints.md#puro-across-five-workloads).
