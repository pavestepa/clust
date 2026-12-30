# Todo Backend with native PURO model rules

**Only the four-thread socket result meets the 3% threshold.** For M5, the
median paired differences from P0 were −5.76%, −7.20% and −1.37% on one,
two and four server threads. The four-thread 95% interval was [−2.47%, +1.47%].
At four threads the original OOP server also performed well. Its comparison
with M5 was inconclusive. The two-thread candidate achieved 1,577,587
replies/s and 0.827 ms p99. Its four-thread counterpart had similar throughput
and 1.093 ms p99 with much higher server CPU time.

On the full API, M5 improved throughput by 8.45% relative to OOP and remained
8.54% behind the flat collection implementation. M1 removed the temporary
descriptor and per-byte push loop on eligible assignments, while preserving
an independently owned allocation. M2 eliminated 4,096 equal replacements.
M4 saved another 8,192 allocations through destination reuse. M5 used an
8-bit liveness mask, reducing the row stride from 48 to 40 bytes. The peak
live vector storage fell from 206,509 to 174,924 bytes. The data support
keeping the rules available for experiments. They do not establish a
consistent 1–3% gap across configurations.

## Which paths ran

The [separate probe](../../../todo/objects/puro_probe.py) counts LLVM block
entries in a single-worker M5 build. [Raw counts](counts.json) include one
extra client warm-up cycle per connection in the socket process, for
33,792 cycles in total. The collection probe covers one 20,992-request replay.

| Guard or operation | Point server | Collection |
|---|---:|---:|
| Bulk native byte imports | 202,752 | 0 |
| Byte snapshot attempts | 67,584 | 32,768 |
| Equal replacements skipped | 0 | 4,096 |
| Reused destination storage | 31,251 | 8,192 |
| New snapshot allocations | 36,333 | 20,480 |
| Boolean stores skipped | 101,376 | 20,480 |
| Full-range serialization copies elided | 0 | 0 |

The point adapter materializes a model from its native row and writes the
row through raw pointers. The row encoder already reads native bytes.
A bytewise equality check in the model setter therefore saves no title
writes for this particular workload. Its remaining allocation count is
a useful target for further work. The managed collection writer passes
a field directly to the core append. Both builds select M3 immutable field
reads. Neither contains the explicit copy-to-append pattern exercised by
the separate Packet regression test. Eliminating snapshots across the
service, repository and dynamic writer remains an open lifetime problem.

All eight compiler mode tests passed. Each stage passed shared CRUD,
byte comparison, the independent mutation oracle and separate sanitizer
runs. Release builds used the same P8+P9 compiler bootstrap configuration
as the original compiler. This study preceded the [U13 default](../model-study/README.md).

## Protocol

31 December 2026 on Darwin arm64. [Runner](../../../todo/objects/puro.py) · [Validation and tables](../../../todo/objects/puro_summary.py) · [Compiler rules](../../../../docs/native-compiler-checkpoints.md#model-storage-experiments)

[Raw M1](m1.json) · [Raw M2](m2.json) · [Raw M3](m3.json) · [Raw M4](m4.json) · [Raw M5](m5.json)

Each stage includes all previous rules. Only the candidate uses the new model
selector. The application, service, repositories, writer, HTTP/JSON handler,
native archive and clients stay fixed. The controls are the original OOP and
flat Clust P0 servers, Rust Hyper and the handwritten ARM64 server from
[the equal-thread comparison](../../2026-12-29/todo-objects/README.md).
The runner checks their hashes before each rotation. The files include the
actual PURO decisions for both variants. A decision identifies generated
code. Runtime guards may still select the original code.

**Sockets.** In-memory point CRUD on 1,024 socket pairs with two independent
generators. Each run checks the actual server thread count. Each combination
gets a 2,048-cycle warm-up and 15 timed runs of 32,768 cycles with seven
requests per cycle. The 15 combinations rotate through every position. Each
stage covers 51,609,600 timed requests. Preflight includes cross-owner CRUD,
competing deletes, sparse IDs and sanitizer checks. There is no PostgreSQL
or TCP listener in this test. The P0 adapter stores native rows and encodes
the stored row while holding its shard lock. A change at M5 can affect local
model layout here, but this test cannot measure the array stride.

**Collection.** The full application processes 20,992 HTTP requests per run,
including list queries and deletes. This is a separate single-threaded replay
through files, including process startup and I/O. The three executables
rotate for 33 rounds after warm-up. Every response stream must match the
reference hash. The extra mutation stream covers repeated writes, changing
lengths, maximum-sized titles, escaping, deletion and stale reads. The
instrumented LLVM builds run separately from timed builds. Allocation counts
refer to calls through vector realloc, and the peak measures requested live
bytes, independently of process RSS. All probes must end at zero live bytes.

**Interpretation.** Changes pair candidate and control in the same round at
the same width. Intervals bootstrap the median of relative RPS changes with
10,000 resamples of complete pairs. These intervals describe this host and
run. A 1–3% gap requires a candidate reaching at least 97% of P0. A single
point estimate inside the band with a lower confidence bound below −3%
does not establish that result. The control binaries are repeated for each
stage to expose drift. Cross-stage differences alone cannot isolate small
effects.

## Socket throughput

Median replies per second. Each row uses fresh measurements of all controls.
The last two columns give median paired changes in percent with 95% bootstrap intervals.

| Stage | Threads | Candidate | OOP | P0 | Hyper | ARM64 | vs OOP | vs P0 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| M1 | 1 | 720,874 | 714,692 | 767,455 | 353,758 | 1,062,111 | +1.48% [+0.04, +5.79] | -5.74% [-7.92, -2.15] |
| M1 | 2 | 1,527,109 | 1,523,253 | 1,661,366 | 558,108 | 1,668,025 | +0.64% [-1.05, +2.63] | -7.96% [-9.11, -6.26] |
| M1 | 4 | 1,506,273 | 1,497,858 | 1,505,172 | 1,020,669 | 1,471,634 | +0.59% [-6.77, +2.37] | -0.72% [-4.54, +0.69] |
| M2 | 1 | 740,055 | 731,241 | 780,544 | 359,306 | 1,068,353 | +1.67% [+0.18, +3.30] | -4.22% [-5.67, -0.78] |
| M2 | 2 | 1,557,047 | 1,551,472 | 1,674,345 | 572,432 | 1,747,957 | +0.23% [-1.58, +1.32] | -6.93% [-8.50, -6.49] |
| M2 | 4 | 1,577,897 | 1,558,574 | 1,574,785 | 1,052,614 | 1,529,184 | +0.80% [-7.31, +8.98] | -1.34% [-7.79, +0.10] |
| M3 | 1 | 751,859 | 731,349 | 786,904 | 360,908 | 1,080,465 | +2.80% [+0.89, +4.46] | -4.63% [-6.01, -2.95] |
| M3 | 2 | 1,575,983 | 1,553,165 | 1,690,094 | 578,865 | 1,743,731 | +1.17% [-0.01, +2.06] | -6.63% [-7.60, -5.70] |
| M3 | 4 | 1,560,023 | 1,572,712 | 1,580,378 | 1,053,565 | 1,542,983 | -0.89% [-3.70, +0.62] | -2.82% [-8.89, +0.14] |
| M4 | 1 | 745,947 | 743,003 | 785,617 | 359,785 | 1,081,569 | +1.86% [-0.36, +2.20] | -5.21% [-6.56, -4.34] |
| M4 | 2 | 1,575,651 | 1,545,117 | 1,687,601 | 581,865 | 1,750,788 | +2.01% [+1.13, +2.90] | -6.87% [-7.98, -5.51] |
| M4 | 4 | 1,594,932 | 1,551,116 | 1,577,198 | 1,063,216 | 1,549,560 | +1.23% [-0.86, +9.24] | +0.43% [-1.34, +3.03] |
| M5 | 1 | 744,932 | 734,807 | 789,855 | 366,108 | 1,073,816 | +2.14% [+0.59, +3.09] | -5.76% [-7.17, -4.44] |
| M5 | 2 | 1,577,587 | 1,557,851 | 1,689,490 | 576,648 | 1,798,133 | +1.65% [+0.46, +2.59] | -7.20% [-7.41, -6.10] |
| M5 | 4 | 1,568,133 | 1,598,926 | 1,581,792 | 1,052,635 | 1,527,208 | -2.24% [-4.83, +0.83] | -1.37% [-2.47, +1.47] |

## Collection replay

| Stage | Candidate RPS | OOP RPS | Flat RPS | vs OOP | vs flat | Allocations | Requested bytes | Peak live bytes |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| M1 | 2,194,888 | 2,091,045 | 2,494,247 | +4.92% [+3.18, +6.41] | -10.88% [-12.35, -9.97] | 40,993 | 2,266,463 | 206,509 |
| M2 | 2,177,565 | 2,042,272 | 2,399,714 | +8.15% [+7.26, +9.72] | -9.85% [-10.89, -7.57] | 36,897 | 2,016,162 | 206,509 |
| M3 | 2,135,703 | 2,023,398 | 2,371,129 | +5.55% [+3.53, +6.47] | -10.26% [-11.14, -8.35] | 36,897 | 2,016,162 | 206,509 |
| M4 | 2,180,487 | 2,015,490 | 2,348,153 | +7.76% [+6.54, +8.67] | -7.53% [-8.81, -6.59] | 28,705 | 1,942,434 | 207,692 |
| M5 | 2,166,366 | 1,994,679 | 2,364,885 | +8.45% [+6.29, +9.74] | -8.54% [-9.28, -7.82] | 28,705 | 1,876,930 | 174,924 |

## Socket latency and resource use

Each cell gives median per-run p99 in milliseconds, peak RSS in MiB and server CPU in milliseconds.

| Stage | Threads | Candidate | Clust OOP | Clust P0 | Rust Hyper | ARM64 |
|---|---:|---:|---:|---:|---:|---:|
| M1 | 1 | 1.791 / 14.23 / 337.6 | 1.812 / 14.28 / 340.8 | 1.683 / 14.11 / 318.5 | 3.427 / 35.97 / 681.8 | 1.190 / 7.83 / 227.9 |
| M1 | 2 | 0.878 / 14.59 / 319.4 | 0.887 / 14.61 / 321.0 | 0.812 / 14.44 / 296.2 | 2.266 / 35.98 / 859.1 | 0.779 / 7.88 / 281.4 |
| M1 | 4 | 1.150 / 14.59 / 600.7 | 1.155 / 14.62 / 600.2 | 1.168 / 14.42 / 599.1 | 1.801 / 38.09 / 937.0 | 1.313 / 7.91 / 611.5 |
| M2 | 1 | 1.673 / 14.27 / 328.9 | 1.715 / 14.27 / 333.3 | 1.582 / 14.11 / 312.5 | 3.411 / 36.00 / 671.5 | 1.139 / 7.83 / 226.1 |
| M2 | 2 | 0.851 / 14.59 / 315.0 | 0.849 / 14.61 / 315.9 | 0.821 / 14.44 / 293.8 | 2.164 / 35.98 / 837.7 | 0.725 / 7.88 / 272.6 |
| M2 | 4 | 1.064 / 14.62 / 580.0 | 1.098 / 14.62 / 590.2 | 1.093 / 14.42 / 583.4 | 1.771 / 37.80 / 909.3 | 1.292 / 7.91 / 598.1 |
| M3 | 1 | 1.666 / 14.19 / 324.7 | 1.736 / 14.27 / 333.6 | 1.563 / 14.11 / 310.3 | 3.292 / 35.95 / 668.3 | 1.106 / 7.83 / 223.9 |
| M3 | 2 | 0.839 / 14.53 / 311.0 | 0.859 / 14.62 / 315.4 | 0.796 / 14.44 / 291.9 | 2.152 / 36.03 / 828.6 | 0.730 / 7.88 / 273.1 |
| M3 | 4 | 1.114 / 14.52 / 583.5 | 1.086 / 14.62 / 577.8 | 1.091 / 14.42 / 577.5 | 1.756 / 37.81 / 907.0 | 1.242 / 7.91 / 590.8 |
| M4 | 1 | 1.666 / 14.22 / 326.7 | 1.692 / 14.27 / 328.1 | 1.562 / 14.11 / 311.1 | 3.325 / 35.95 / 670.4 | 1.125 / 7.83 / 224.4 |
| M4 | 2 | 0.837 / 14.53 / 311.7 | 0.870 / 14.61 / 316.8 | 0.790 / 14.44 / 291.8 | 2.129 / 36.03 / 827.9 | 0.726 / 7.88 / 271.7 |
| M4 | 4 | 1.047 / 14.56 / 573.1 | 1.082 / 14.62 / 578.8 | 1.102 / 14.42 / 579.0 | 1.733 / 37.53 / 899.5 | 1.272 / 7.91 / 590.0 |
| M5 | 1 | 1.668 / 14.23 / 327.3 | 1.693 / 14.28 / 332.2 | 1.552 / 14.11 / 309.3 | 3.284 / 35.92 / 658.4 | 1.120 / 7.83 / 225.2 |
| M5 | 2 | 0.827 / 14.56 / 310.9 | 0.861 / 14.61 / 314.4 | 0.803 / 14.44 / 291.9 | 2.155 / 36.00 / 831.1 | 0.695 / 7.88 / 267.8 |
| M5 | 4 | 1.093 / 14.58 / 580.1 | 1.055 / 14.62 / 572.8 | 1.090 / 14.42 / 576.2 | 1.728 / 37.62 / 908.4 | 1.336 / 7.91 / 600.7 |
