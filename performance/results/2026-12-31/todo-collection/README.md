# Todo Backend with PURO collection optimizations

**M10 closed the original gap on the collection replay.** M6 had been
9.22% behind the frozen flat program. M10 finished 0.56% behind it in the
120-round stage comparison and 0.18% behind it in the independent
240-round confirmation. Both intervals include zero. The confirmation
showed a 10.88% gain over M6 with a 95% interval of +9.94% to +12.31%.

**Applying the new compiler to both programs changes the conclusion.**
The flat program benefits from M8 and M9 too. M10 was 2.80% behind the
equally optimized flat program in the stage comparison and 3.26% behind
in the confirmation. The latter interval spans a gap of 1.65% to 3.77%.
The data do not establish a reliable 3% ceiling against this moving control.
This study used the opt-in M10 level. Select `CLUST_PURO_MODELS=10` to
replay it after the [U13 promotion](../model-study/README.md).

## Where the time went

In the diagnostic replay, M6 spent an extra 345 µs on creates and 309 µs on
renames relative to the original flat router. Together these two operations
account for roughly 69% of the 946 µs difference between median total
route times. Listing the 16 live rows was already faster by 47 µs. The
flat router writes the validated range into a row. The application assembles
a temporary byte array, updates the model through the service, preserves
independent ownership in the repository and serializes the result.
The measured gap includes these operations and the generated codec code.
It cannot all be attributed to the physical stride of `Array<Todo>`.

| Stage | Compiler change | Evidence from the collection runs |
|---|---|---|
| M7 | Extend the lifetime proof to byte ranges assembled with reserve and append. | 8,192 temporary heap allocation calls disappeared, one per create and rename. The input is still copied into private storage. |
| M8 | Make short literal widths visible to LLVM through small byte-operation wrappers. | The compiler found 13 match and 14 append sites. Heap allocation counts stayed unchanged. Throughput rose by 3.97% over M7. |
| M9 | Verify recursive decimal output on both paths and write short values with digit pairs. | 62,463 fast writes and one fallback. M9 gained 2.15% over M8. The rebuilt flat control also improved. |
| M10 | Give small owned fields a reusable 64-slot slab, with an ordinary heap fallback. | 4,096 claims and 4,096 releases. The slab saved the remaining 4,096 setter allocations on this input. |

M10 made 33 vector heap allocation calls, down from 12,321 in M6.
The fixed storage costs 8,192 bytes plus an eight-byte atomic bitmap per
eligible module. The heap probe excludes that storage. Peak live vector
heap bytes changed only from 174,823 to 173,312. The principal effect is
less allocation work. This comparison does not imply a matching decrease
in total memory use.

**Scope of the result.** With 4,096 simultaneous live records only 64
inserts used a slot, and M10's incremental gain over M9 was inconclusive.
On the original mix the remaining diagnostic gap to the rebuilt flat
program is largest on title and flag updates. The specialized code still
copies data from the repository into temporary models. A separate LLVM
experiment forcing the controller and service calls inline showed no
consistent benefit and was left out of the compiler.

**Socket control.** The point adapter had identical LLVM IR and executable
text at M6 through M10. The full executable hashes also include link and
signing metadata. The repeated socket results illustrate measurement
variation. They do not measure scaling of the collection API.

**Verification.** All ten compiler mode tests passed. A separate
[four-thread test](../../../todo/objects/check_model_slots.py) linked the
emitted slot helpers to a handoff harness. Each of four threads claimed 21
buffers per round and released another worker's buffers over 256 rounds.
The process verified each byte and an all-free final bitmap. Both the
AddressSanitizer/UndefinedBehaviorSanitizer and ThreadSanitizer runs passed.

## Full collection API

Median replies per second. Paired percentage changes use 95% bootstrap intervals. The previous build is the preceding cumulative stage in the same rotation.

| Stage | Candidate | M6 | OOP | Frozen flat | Same-stage flat | vs previous | vs frozen flat | vs same-stage flat |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| M7 | 2,373,084 | 2,332,056 | 2,143,978 | 2,576,364 | 2,565,449 | +1.43% [+0.44, +2.31] | -8.17% [-8.86, -7.29] | -7.82% [-8.92, -7.24] |
| M8 | 2,428,898 | 2,306,022 | 2,150,046 | 2,533,990 | 2,548,352 | +3.97% [+3.22, +5.03] | -4.18% [-5.13, -3.22] | -4.81% [-5.59, -3.97] |
| M9 | 2,496,188 | 2,315,254 | 2,136,812 | 2,549,462 | 2,629,095 | +2.15% [+1.76, +3.06] | -2.42% [-3.17, -0.88] | -5.12% [-5.71, -3.89] |
| M10 | 2,554,614 | 2,320,290 | 2,159,362 | 2,564,830 | 2,633,382 | +1.03% [+0.24, +1.92] | -0.56% [-1.22, +0.19] | -2.80% [-4.41, -1.76] |

## Collection storage and guard counts

The storage probe counts vector heap allocation calls and requested bytes. It excludes stack buffers and the fixed slab. RSS is the median peak of the timed processes.

| Stage | Heap calls | Requested bytes | Peak live heap bytes | Peak RSS MiB | Stack binds | Digit fast path | Slot claims | Heap fallbacks from pool |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| M7 | 4,129 | 588,561 | 174,744 | 1.72 | 28,928 | 0 | 0 | 0 |
| M8 | 4,129 | 588,561 | 174,744 | 1.70 | 28,928 | 0 | 0 | 0 |
| M9 | 4,129 | 588,561 | 174,744 | 1.70 | 28,928 | 62,463 | 0 | 0 |
| M10 | 33 | 338,260 | 173,312 | 1.62 | 28,928 | 62,463 | 4,096 | 0 |

## Diagnostic time by operation

Median total microseconds per request class over a complete replay. The last row uses the final compiler stage on the flat source. Totals use the median of each run's sum.

| Build | Create | Get | Set flag | Rename | Delete | List | Total |
|---|---:|---:|---:|---:|---:|---:|---:|
| flat | 603.7 | 284.1 | 370.8 | 328.2 | 171.2 | 424.4 | 2,184.4 |
| m6 | 948.8 | 386.4 | 504.0 | 637.6 | 273.4 | 377.2 | 3,130.5 |
| m7 | 852.2 | 385.7 | 506.7 | 496.3 | 285.0 | 377.4 | 2,907.0 |
| m8 | 824.8 | 333.5 | 432.6 | 437.9 | 263.2 | 338.2 | 2,636.0 |
| m9 | 762.7 | 274.3 | 379.2 | 389.3 | 247.8 | 311.2 | 2,365.9 |
| m10 | 616.3 | 286.3 | 381.2 | 392.1 | 171.6 | 318.3 | 2,171.6 |
| flat_current | 565.4 | 212.6 | 289.4 | 273.5 | 130.7 | 407.9 | 1,879.7 |

## Independent confirmation

The 240 additional rounds use the same binaries and input. Each order is also run in reverse to balance adjacent launches. These samples are reported separately from the stage comparisons.

| Build | Median RPS | M10 vs build |
|---|---:|---:|
| M10 | 2,621,415 | — |
| M6 | 2,364,014 | +10.88% [+9.94, +12.31] |
| Frozen flat | 2,641,250 | -0.18% [-0.82, +0.45] |
| Same-stage flat | 2,695,436 | -3.26% [-3.77, -1.65] |

## Live set sensitivity

Independent 20,480-request streams without lists or missing reads. Each run includes 4,096 inserts. Delete batches change the number of simultaneous live rows. Median replies per second over 48 rounds.

| Live rows | M6 | M9 | M10 | Same-stage flat | M10 vs M9 | M10 vs flat | Pool claims | M10 heap calls |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 16 | 2,419,586 | 2,590,054 | 2,634,027 | 2,740,204 | +1.92% [+1.32, +3.53] | -4.34% [-5.99, -3.00] | 4,096 | 31 |
| 256 | 2,443,337 | 2,636,954 | 2,654,784 | 2,785,606 | +0.11% [-1.99, +1.33] | -4.77% [-6.54, -4.14] | 1,024 | 3,103 |
| 4,096 | 2,472,169 | 2,619,771 | 2,608,531 | 2,766,090 | -0.30% [-2.00, +1.45] | -5.39% [-7.33, -2.46] | 64 | 4,063 |

## Socket throughput

Median replies per second with paired changes relative to the frozen P0 server.

| Stage | Threads | Candidate | M6 | OOP | P0 | Hyper | ARM64 | vs P0 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| M7 | 1 | 769,984 | 772,904 | 728,868 | 781,832 | 358,302 | 1,079,919 | -0.88% [-1.87, -0.42] |
| M7 | 2 | 1,662,548 | 1,660,844 | 1,543,932 | 1,683,064 | 575,985 | 1,737,098 | -1.28% [-2.31, -0.93] |
| M7 | 4 | 1,577,500 | 1,580,832 | 1,577,250 | 1,573,235 | 1,059,014 | 1,519,714 | +0.47% [-1.17, +1.95] |
| M8 | 1 | 773,249 | 772,176 | 726,484 | 781,852 | 355,209 | 1,077,494 | -1.25% [-1.53, -0.63] |
| M8 | 2 | 1,664,376 | 1,661,919 | 1,542,308 | 1,681,769 | 573,492 | 1,732,294 | -1.06% [-1.75, -0.41] |
| M8 | 4 | 1,573,808 | 1,579,440 | 1,576,104 | 1,579,964 | 1,059,132 | 1,523,190 | -0.37% [-1.55, +0.91] |
| M9 | 1 | 768,984 | 768,427 | 724,348 | 785,264 | 357,425 | 1,075,125 | -1.54% [-2.52, -1.00] |
| M9 | 2 | 1,664,416 | 1,665,528 | 1,548,179 | 1,684,144 | 571,632 | 1,732,360 | -1.17% [-1.46, -0.85] |
| M9 | 4 | 1,571,620 | 1,567,945 | 1,581,313 | 1,577,072 | 1,065,304 | 1,519,803 | -0.58% [-0.85, +0.20] |
| M10 | 1 | 769,878 | 769,142 | 728,096 | 780,811 | 357,588 | 1,073,552 | -1.41% [-1.99, -0.72] |
| M10 | 2 | 1,662,042 | 1,655,650 | 1,536,724 | 1,682,711 | 577,234 | 1,739,198 | -1.07% [-1.40, -0.66] |
| M10 | 4 | 1,571,610 | 1,566,047 | 1,571,608 | 1,572,496 | 1,058,638 | 1,531,132 | -0.31% [-1.91, +0.77] |

## Socket latency and resource use

Median per-run p99 in milliseconds, peak RSS in MiB and server CPU in milliseconds.

| Stage | Threads | Candidate | M6 | OOP | P0 | Hyper | ARM64 |
|---|---:|---:|---:|---:|---:|---:|---:|
| M7 | 1 | 1.631 / 14.12 / 316.7 | 1.634 / 14.11 / 315.8 | 1.756 / 14.27 / 334.0 | 1.606 / 14.11 / 312.4 | 3.387 / 35.88 / 671.9 | 1.123 / 7.83 / 224.1 |
| M7 | 2 | 0.746 / 14.45 / 296.6 | 0.743 / 14.44 / 296.9 | 0.821 / 14.59 / 317.7 | 0.741 / 14.44 / 293.2 | 2.184 / 35.98 / 834.4 | 0.700 / 7.88 / 274.6 |
| M7 | 4 | 1.139 / 14.45 / 582.1 | 1.151 / 14.44 / 579.8 | 1.114 / 14.62 / 580.7 | 1.160 / 14.42 / 581.3 | 1.786 / 37.73 / 902.9 | 1.378 / 7.91 / 601.4 |
| M8 | 1 | 1.639 / 14.11 / 315.9 | 1.623 / 14.11 / 316.2 | 1.772 / 14.27 / 335.2 | 1.626 / 14.11 / 312.7 | 3.447 / 35.88 / 678.1 | 1.126 / 7.83 / 224.7 |
| M8 | 2 | 0.742 / 14.44 / 296.5 | 0.741 / 14.43 / 296.6 | 0.818 / 14.61 / 317.8 | 0.743 / 14.42 / 293.5 | 2.200 / 35.97 / 837.1 | 0.712 / 7.88 / 275.4 |
| M8 | 4 | 1.130 / 14.44 / 582.2 | 1.119 / 14.44 / 580.6 | 1.124 / 14.61 / 581.8 | 1.139 / 14.42 / 581.1 | 1.804 / 37.44 / 904.6 | 1.354 / 7.91 / 599.1 |
| M9 | 1 | 1.642 / 14.11 / 317.5 | 1.642 / 14.12 / 317.7 | 1.793 / 14.28 / 336.1 | 1.603 / 14.11 / 311.2 | 3.426 / 35.91 / 674.4 | 1.145 / 7.83 / 225.2 |
| M9 | 2 | 0.746 / 14.44 / 296.1 | 0.736 / 14.45 / 296.0 | 0.815 / 14.62 / 317.5 | 0.742 / 14.42 / 293.4 | 2.205 / 35.96 / 838.9 | 0.709 / 7.88 / 275.2 |
| M9 | 4 | 1.119 / 14.44 / 581.9 | 1.143 / 14.45 / 583.2 | 1.110 / 14.61 / 581.8 | 1.142 / 14.44 / 582.6 | 1.815 / 37.41 / 900.2 | 1.347 / 7.91 / 599.7 |
| M10 | 1 | 1.634 / 14.09 / 317.0 | 1.628 / 14.11 / 317.7 | 1.771 / 14.28 / 334.7 | 1.607 / 14.11 / 312.9 | 3.412 / 35.98 / 673.5 | 1.131 / 7.83 / 225.4 |
| M10 | 2 | 0.742 / 14.42 / 296.6 | 0.748 / 14.44 / 297.8 | 0.818 / 14.61 / 319.5 | 0.733 / 14.42 / 293.6 | 2.180 / 35.97 / 831.1 | 0.700 / 7.88 / 274.3 |
| M10 | 4 | 1.165 / 14.42 / 582.7 | 1.157 / 14.44 / 584.3 | 1.131 / 14.62 / 581.8 | 1.146 / 14.44 / 582.3 | 1.812 / 37.51 / 903.0 | 1.370 / 7.91 / 598.5 |

## What ran

Darwin arm64, 31 December 2026. All timed candidates came from the release
native compiler with P8+P9 bootstrap, checked arithmetic and cumulative model
rules. The application, service, repository, interface, flat router, transport,
runtime and client sources were unchanged. The original targets are the
[M6 study](../todo-lifetimes/README.md) binaries, including its original
flat control. Numbers here use fresh measurements of those binaries.

**Collection.** One warm-up, then 120 rounds per stage with all builds
rotating through every launch position equally often. The 20,992-request
corpus has 4,096 creates, 4,352 individual reads including misses, 4,096 flag
updates, 4,096 renames, 4,096 deletes and 256 list requests. Each run starts a
new single-threaded process and uses the same HTTP input and response files.
Times include startup and I/O. Every output stream must match the M6 response
hash. For M7 the preceding build and the frozen M6 control are the same
entry. Later stages include both. The flat source is also rebuilt at every
level. This second control measures the gap when both programs benefit from
the text and number transformations.

**Confirmation.** A separate 240-round replay after the stage rotations
uses the same M10, M6 and two flat binaries. It balances launch position
and reverses the order every four rounds. The published stage results
stand on their own. The confirmation does not replace any round.

**Live set sensitivity.** The main corpus deletes each group of 16 rows
before inserting the next group. A second corpus delays those deletes to
expose 16, 256 or 4,096 live rows. It retains all 4,096 creates, successful
point reads, done updates, title updates and deletes. It omits the list
requests and reads of deleted records to avoid changing the number of
serialized records as the live set grows. Within each size, four binaries
rotate for 48 rounds. Every result matches a checked reference. The
instrumented runs count slot acquisitions, returns and heap fallbacks.

**Route diagnostics.** A separate [transport wrapper](../../../todo/objects/route_probe.c)
records uptime from the return of the body reader to the first response
write, after identifying each operation in the known replay corpus. This
includes route parsing, repository operations, serialization and response
header construction. It excludes most transport time, process startup and
final cleanup. The clock reads perturb short requests. Use the per-operation
times to locate differences, not to reconstruct end-to-end throughput. The
instrumented runs use the timed builds' original LLVM modules, check every
response hash and rotate the builds for 42 rounds.

**Memory and correctness.** Separate instrumented executables count vector
allocator calls and guard outcomes. Heap bytes exclude stack buffers, static
storage, allocator overhead, the native transport and other runtime resources.
Peak RSS includes the process. The collection preflight covers bad input,
split headers, cross-record updates and deletes. The candidate runs both
the main replay and a second 2,144-request mutation stream under
AddressSanitizer with a sanitizer-enabled transport. The latter must match
an independent oracle and the original OOP responses. The compiler tests
run all levels from 0 to 10 and compare disabled and analysis IR.
The [new fixture](../../../../cli/tests/fixtures/puro_collection.cl)
checks capacity observations, 256-byte growth, 80 live models, slot reuse,
growth of a pooled value, the 128/129-byte boundary, empty fields, every
decimal from 0 through 10,001, the maximum unsigned 64-bit value and a
near-miss writer with a different digit offset.

**Sockets.** In-memory point CRUD on 1,024 socket pairs with two independent
load generators. The native table and external HTTP/JSON codec bypass the
new collection rules. The runner checks actual server thread counts, shared
CRUD, sparse IDs and competing deletes, with a separate sanitizer check.
All six builds at one, two and four server threads rotate through the 18
launch positions twice. Each combination gets a 2,048-cycle warm-up and 36
timed runs of 32,768 seven-request cycles. This amounts to 148,635,648
timed requests per stage. The benchmark excludes a TCP listener and
PostgreSQL. The [code fingerprints](code.json) contain the SHA-256 of
the point LLVM IR and of the executable text dump from `otool -t`
without its first two header lines. These are separate from the complete
binary hashes recorded in the raw rotations.

**Statistics.** Throughput columns are medians, rounded to the nearest
reply per second. Differences are medians of the per-round ratios minus
one. The percentages can differ from a ratio of column medians. Intervals
use the 2.5th and 97.5th percentiles over 10,000 resamples of complete pairs
with a fixed seed. They describe variation within this run on this host.

## Reproduction and raw results

[Run instructions](../../../todo/objects/README.md#collection-optimization-study) ·
[Validation and tables](../../../todo/objects/collection_summary.py) ·
[Compiler rules](../../../../docs/native-compiler-checkpoints.md#model-storage-experiments) ·
[Route samples](routes.json) · [Confirmation](confirmation.json) ·
[Live sets](pressure.json)

| Stage | Rotations | Guard counters |
|---|---|---|
| M7 | [m7.json](m7.json) | [m7-counts.json](m7-counts.json) |
| M8 | [m8.json](m8.json) | [m8-counts.json](m8-counts.json) |
| M9 | [m9.json](m9.json) | [m9-counts.json](m9-counts.json) |
| M10 | [m10.json](m10.json) | [m10-counts.json](m10-counts.json) |
