# Todo Backend with interprocedural model lifetime analysis

**M6 was within 3% of P0 at every tested thread count on point CRUD.**
The paired median gaps were 1.95%, 0.81% and 0.41% at one, two and four
server threads. All three 95% intervals stayed inside ±3%. The comparison
at four threads included zero. M5 was already within the threshold on four
threads. No application source changes were required.
Select the original M6 experiment with `CLUST_PURO_MODELS=6`. The [U13 promotion](../model-study/README.md) followed this study.

**Two threads were the efficient choice on this host.** Against the frozen
M5, M6 improved throughput by 3.60% at one thread and 6.49% at two.
Adding two more M6 threads raised median throughput by only 0.73%, with
nearly identical p99 latency and 90% more server CPU time. At four threads
the M6 advantage over M5 was inconclusive and the original OOP server
was 0.54% ahead on the paired comparison. M6 p99 also rose from the M5
value of 0.640 ms to 0.677 ms at that width.

**The full collection API still has a gap.** The field proof eliminated
16,384 calls to the vector allocator in this replay, reducing calls by
57.08% and requested bytes by 53.34%. Peak live vector storage fell by just
101 bytes. Throughput relative to M5 changed by +0.22%, with an interval
spanning zero. M6 was 9.22% behind the separate flat router. Probe counts
show 4,096 owned setter allocations remain. The next measurement should
isolate persistent row storage, listing and serialization costs.

The single-worker point probe recorded zero vector allocator calls in
the measured Clust module, down from 239,085 on M5. This excludes native
table allocations, runtime and transport storage. The 202,752 imports
and 67,584 writes into stack storage show that byte copies still occur.

## Socket throughput

Median replies per second with median paired changes and 95% bootstrap intervals.

| Threads | M6 | M5 | OOP | P0 | Hyper | ARM64 | vs M5 | vs OOP | vs P0 |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 796,771 | 769,472 | 751,192 | 811,348 | 382,440 | 1,102,680 | +3.60% [+3.19, +4.09] | +5.62% [+4.79, +6.76] | -1.95% [-2.21, -1.22] |
| 2 | 1,717,968 | 1,613,747 | 1,587,958 | 1,732,794 | 613,109 | 1,855,770 | +6.49% [+5.56, +7.50] | +8.17% [+7.16, +8.75] | -0.81% [-1.85, -0.03] |
| 4 | 1,730,466 | 1,729,809 | 1,737,580 | 1,740,202 | 1,129,707 | 1,592,157 | +0.19% [-1.19, +0.82] | -0.54% [-1.51, -0.10] | -0.41% [-1.34, +0.18] |

## Paired comparisons in the same rotation

| Threads | OOP vs P0 | M5 vs P0 | M6 vs P0 | M6 vs Hyper | M6 vs ARM64 |
|---:|---:|---:|---:|---:|---:|
| 1 | -7.06% [-7.79, -6.62] | -4.88% [-5.53, -4.62] | -1.95% [-2.21, -1.22] | +108.23% [+106.36, +109.12] | -27.79% [-28.21, -27.09] |
| 2 | -8.56% [-9.10, -7.07] | -7.06% [-7.79, -5.64] | -0.81% [-1.85, -0.03] | +180.81% [+177.93, +183.91] | -7.47% [-8.01, -6.71] |
| 4 | +0.50% [-0.22, +1.03] | -0.11% [-1.26, +0.71] | -0.41% [-1.34, +0.18] | +52.85% [+51.08, +54.37] | +8.08% [+4.50, +9.14] |

## Socket latency and resource use

Each cell gives median per-run p99 in milliseconds, peak RSS in MiB and server CPU in milliseconds.

| Threads | M6 | M5 | OOP | P0 | Hyper | ARM64 |
|---:|---:|---:|---:|---:|---:|---:|
| 1 | 1.505 / 14.11 / 306.2 | 1.578 / 14.23 / 316.7 | 1.631 / 14.28 / 324.1 | 1.472 / 14.11 / 300.9 | 3.113 / 35.91 / 630.0 | 1.027 / 7.83 / 219.3 |
| 2 | 0.678 / 14.44 / 286.4 | 0.750 / 14.56 / 304.8 | 0.754 / 14.59 / 308.8 | 0.679 / 14.44 / 284.6 | 2.006 / 35.98 / 783.2 | 0.582 / 7.88 / 259.8 |
| 4 | 0.677 / 14.44 / 543.9 | 0.640 / 14.58 / 541.8 | 0.639 / 14.62 / 541.6 | 0.649 / 14.44 / 542.1 | 1.146 / 37.06 / 851.9 | 0.719 / 7.91 / 590.5 |

## Collection replay

| Build | Median RPS | M6 vs build | Vector allocations | Requested bytes | Peak live bytes |
|---|---:|---:|---:|---:|---:|
| M6 | 2,573,036 | — | 12,321 | 875,726 | 174,823 |
| M5 | 2,554,854 | +0.22% [-1.35, +1.12] | 28,705 | 1,876,930 | 174,924 |
| OOP | 2,365,934 | +8.76% [+6.90, +9.43] | 40,993 | 2,266,463 | 206,509 |
| Flat | 2,816,846 | -9.22% [-9.70, -8.18] | 40 | 1,059,312 | 533,760 |

## Untimed counts

One server worker, including a warm-up cycle per connection, and one full collection replay. The allocation row counts calls to realloc in the emitted module. Separate handler and runtime allocations are outside this counter.

| Operation | Point M5 | Point M6 | Collection M5 | Collection M6 |
|---|---:|---:|---:|---:|
| Vector allocation calls | 239,085 | 0 | 28,705 | 12,321 |
| Stack buffer bindings | 0 | 473,088 | 0 | 20,736 |
| Snapshot writes into stack storage | 0 | 67,584 | 0 | 20,480 |
| Stack buffer releases | 0 | 473,088 | 0 | 20,736 |
| Push or reserve spills | 0 | 0 | 0 | 0 |
| Bulk byte imports | 202,752 | 202,752 | 0 | 0 |
| New owned setter allocations | 36,333 | 0 | 20,480 | 4,096 |
| Reused owned setter buffers | 31,251 | 0 | 8,192 | 4,096 |
| Skipped equal replacements | 0 | 0 | 4,096 | 4,096 |
| Skipped boolean writes | 101,376 | 101,376 | 20,480 | 20,480 |

## What changed in PURO

[The M6 pass](../../../../compiler/src/puro/puro_lifetimes.cl) follows a fresh
local through moves, reborrows, parameter passing and field projections on
the final physical MIR. The memoized result for each parameter and field
path is read-only, possibly written, or unproven. A possible write and a
closed lifetime on every use are both required. One unproven arm of an
interface call disqualifies the candidate.

The point adapter receives two independent 256-byte stack buffers in
`memory`, one for the input title and one for the temporary model's title.
The collection application receives one in `TodoController.handle`. The
same model survives calls to the service, repository and writer, all within
the caller's lifetime. The repository's stored title still owns its bytes.
The application, HTTP/JSON handler and runtime were unchanged.

Only empty initialized descriptors can bind to stack storage. An oversized
replacement takes the owned copy path. Growth through push or reserve
allocates new storage and transfers the live prefix before publishing its
pointer. Drop skips a tagged stack buffer. The public array type is unchanged.
Reads of capacity, returns of a tracked owner, recursive use, foreign calls
on the tracked operand, suspension and incompatible layouts block this rule.
See the [eligibility and limits](../../../../docs/native-compiler-checkpoints.md#model-storage-experiments).

## Correctness and method

Measured on Darwin arm64 on 31 December 2026. The release compiler reported
bootstrap P8+P9. The original compiler and the new release emitted identical
LLVM IR for both Todo programs at levels 0 and 5 with overflow checks enabled.
All nine compiler mode tests passed. The [lifetime fixture](../../../../cli/tests/fixtures/puro_lifetimes.cl)
ran at levels 0 through 6 and in a separate M6 sanitizer build. It checks
0, 1, 255, 256, 257 and 513 bytes, repeated replacements, initialized
constructors, growth with a nonempty prefix, retained models, indirect
capacity reads, recursion and two different effects behind one interface.

**Sockets.** Same in-memory point CRUD workload as the
[earlier comparison](../todo-puro/README.md). Each process served 1,024
socket pairs with two independent generators. The runner verified actual
server thread counts, cross-owner reads and updates, sparse IDs and competing
deletes. It checked the hashes of all frozen controls, including the original
M5 from the earlier study. The M6 server also passed a separate sanitizer run.
This workload uses a native row table and encodes a row under the shard lock.
It excludes list requests, TCP connection setup and PostgreSQL.

Six builds at three widths rotated through all 18 positions twice. Each
combination had one untimed 2,048-cycle run, then 36 measured runs of 32,768
cycles with seven requests each. This gives 229,376 requests per sample and
148,635,648 timed requests overall. For each width, percentage changes use
the median of within-round throughput ratios minus one. Intervals use the
2.5th and 97.5th percentiles from 10,000 resamples of complete pairs with
a fixed seed. A ratio of the two independently reported medians may differ.
The intervals describe run-to-run variation on this host.

**Collection.** Four builds rotated for 36 measured runs after warm-up.
This separate single-threaded test uses an actual `Array<Todo>` with lists,
inserts, updates and deletes. Each run processed 20,992 HTTP requests
through files, including startup and I/O. Every response matched the
reference hash. A second 2,144-request mutation stream passed an independent
oracle and a byte comparison with the OOP build. Both streams ran under
AddressSanitizer with a sanitizer-enabled transport. All measured vector
storage was released on exit. The flat collection router is a separate
control from the network P0 server.

[Run instructions](../../../todo/objects/README.md#interprocedural-model-lifetimes) ·
[Runner](../../../todo/objects/puro.py) ·
[Validation and tables](../../../todo/objects/puro_summary.py) ·
[Raw rotations](m6.json) · [M5 counters](m5-counts.json) · [M6 counters](m6-counts.json)
