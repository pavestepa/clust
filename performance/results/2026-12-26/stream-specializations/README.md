# R7 through R13 on Darwin arm64

26 December 2026 · [Current decisions](../../../../docs/native-compiler-checkpoints.md#r7-through-r13-specialization-study) · [Reproduction](../../../specializations/README.md) · [All medians and intervals](summary.csv) · [Final samples](r13-final.json)

**R11 reached the throughput of this handwritten ARM64 server at 1,024 streams.**
The paired difference was +1.69% with a 95% interval from −0.28% to +3.59%.
ARM64 retained a lower p99, CPU time and peak RSS than R11. R12 added an
in-memory storage optimization. Its paired throughput lead over ARM64 was
8.64% [7.46%, 11.13%]. This measures complete servers with different I/O
loops on a checked corpus. It does not isolate compiler instruction quality.

## Long HTTP comparison

One owner served 1,024 preconnected streams with 896 timed responses per
stream. Times for p50 and p99 are in microseconds. CPU and peak RSS cover
the server process lifetime including startup, priming and shutdown.

| Build | Requests/s | p50 | p99 | CPU ms | RSS MiB | Throughput vs R345c |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| R345c | 625,582 | 1651.8 | 1861.3 | 1,490.7 | 15.07 | Reference |
| R345c + send cache | 731,810 | 1414.9 | 1671.5 | 1,276.4 | 15.30 | +17.36% [+16.15, +19.66] |
| R11 | 898,105 | 1136.6 | 1322.1 | 1,041.1 | 14.01 | +43.64% [+41.93, +46.16] |
| R12 | 960,052 | 1059.0 | 1174.6 | 974.7 | 13.80 | +54.27% [+52.66, +56.04] |
| R13 | 968,954 | 1050.0 | 1167.4 | 966.0 | 13.85 | +56.05% [+51.26, +58.99] |
| Rust Hyper | 446,109 | 2292.4 | 2559.4 | 2,085.6 | 36.50 | -28.52% [-28.90, -27.32] |
| ARM64 | 885,658 | 1155.6 | 1207.5 | 932.5 | 7.83 | +41.69% [+41.12, +43.14] |

R11 includes R7, R8 and R9. R12 adds the paged store and response borrowing.
R13 adds vector scanning and host CPU tuning. R345c with the send cache keeps
the original scheduler, handler ABI and storage. All five Clust variants use
a Rust I/O owner and native Clust handlers. The two external controls use
Tokio current-thread with Hyper and Serde, and the standalone
[handwritten assembly server](../../../todo/async_pg/server.s). The latter
accepts the trusted corpus with a narrower parser. It is separate from the
assembly codec hosted by Rust.

## Sequential comparisons

Each row is a separate ten-round series at 1,024 streams. The four HTTP
throughput columns are in thousands of requests per second. Both changes
compare the candidate against the specified parent within the same round.
The last column uses the independent binary protocol. The full CSV includes
HTTP at 1, 16, 64 and 1,024 streams and records at 64 and 1,024 streams.

| Trial | Parent | Trial HTTP | R345c | Hyper | ARM64 | HTTP change | Records change |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| [R7](r7.json) | R345c | 618.0 | 603.6 | 446.3 | 877.8 | +3.10% [+0.84, +5.58] | +2.81% [+1.79, +3.76] |
| [R8](r8.json) | R7 | 538.4 | 601.8 | 447.2 | 882.3 | -13.23% [-14.53, -12.66] | -15.79% [-16.86, -14.92] |
| [R9](r9.json) | R8 | 580.6 | 606.2 | 437.2 | 882.1 | +7.75% [+6.74, +8.76] | +9.74% [+9.18, +10.03] |
| [R10](r10.json) | R9 | 568.1 | 606.5 | 447.7 | 879.7 | -1.93% [-2.93, -0.21] | -0.22% [-0.50, +0.13] |
| [R11](r11.json) | R9 | 899.8 | 603.8 | 451.7 | 887.8 | +52.89% [+51.55, +54.64] | +45.85% [+45.12, +46.85] |
| [R12](r12.json) | R11 | 956.1 | 601.8 | 449.3 | 879.5 | +5.91% [+2.18, +6.50] | +0.15% [-0.14, +1.43] |
| [R13](r13.json) | R12 | 977.9 | 604.6 | 448.4 | 881.4 | +1.62% [-1.17, +2.56] | -0.94% [-2.07, +0.30] |

At one HTTP stream R8 lost 70.26% against R7. Each successful request crossed
separate scheduler turns for read, dispatch and send. Fusion recovered most of
that loss. R9 alone still trailed R345c by 5.10% at 1,024 streams. R10 lost
another 1.93% against R9 and was removed from subsequent candidates.
Even R13 at one stream reached only 131.4k requests/s versus 137.7k for
Hyper and 158.3k for ARM64.

## Evidence outside Todo

The second workload has no HTTP, JSON, mutable store or database. It receives
binary records and returns checked weighted sums. The same owner and scheduling
options handle both protocols. Each long sample checks 229,376 binary replies.

| Build | Records/s | p99 µs | Throughput vs R345c |
| --- | ---: | ---: | ---: |
| R345c | 792,266 | 1580.5 | Reference |
| R345c + send cache | 1,031,170 | 1301.6 | +30.18% [+28.74, +30.76] |
| R11 | 1,096,734 | 973.4 | +38.10% [+37.84, +38.88] |
| R12 | 1,088,669 | 984.7 | +37.21% [+36.51, +37.92] |
| R13 | 1,076,253 | 988.4 | +35.93% [+34.33, +36.39] |

Three controls isolate the main source of improvement.

| Change at 1,024 streams | Compared with | HTTP | Records |
| --- | --- | ---: | ---: |
| [Indexed slots and persistent reads](r11index.json) | R9 | +16.88% | +27.33% |
| [One send setup per owned stream](r11send.json) | R9 | +22.85% | +33.53% |
| [Send lease cache alone on the ordinary driver](r11general.json) | R345c | +19.64% | +29.89% |

These short-run effects interact. Adding the percentages would be misleading.
The last check needs neither R7 nor a typed service. Its long-run improvement
persisted across protocols. At one stream its HTTP change of +0.53% had an
interval of −0.25% to +1.31%.

R12 increased long HTTP throughput by 7.55% [5.14%, 8.18%] against R11.
The binary handler never calls the store. Its change was −0.68% [−1.70%, +0.24%].
The separate [counter experiment](index.csv) processes 2,048 unique integers in
a permuted order. It times insertion, mutation and deletion for 96 passes.
Each round checks the final values and empty table. The indexed table allocates
pages of 64 values on demand within a 128 KiB payload budget. Large or negative
keys use a hash map. The experiment isolates lookup layout from title ownership.

| Key distribution | Hash map ns/op | Paged table ns/op | Paired speed ratio |
| --- | ---: | ---: | ---: |
| Dense | 7.58 | 1.70 | 4.45× |
| Half dense, half sparse | 5.87 | 4.45 | 1.31× |
| Sparse | 5.86 | 7.66 | 0.76× |

R13 changed long HTTP throughput by +1.25% [−0.82%, +2.64%] against R12.
Binary throughput fell 1.06% [−2.11%, −0.66%]. This comparison combines the
NEON scanner with host CPU tuning and cannot attribute their costs individually.

The [compiler comparison](cli.json) checked 55 published programs twice, with
PURO on and off. The output matched byte for byte in all 102 successful LLVM
emissions. The same four examples produced matching diagnostics in both modes
(`clust_weak_identity`, `file_read`, `file_write` and `tcp_echo`). The ABI
expansion requires explicit buffer parameters. These comparisons establish
output stability and provide no evidence for a speedup of unrelated code.

## Active connections during one HTTP session

Values are median requests per second. All 1,024 streams stay open and the
active subset changes between complete cycles.

| Active | R345c | R345c + send cache | R11 | R12 | R13 | Rust Hyper | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 16 | 430,842 | 423,690 | 785,841 | 814,885 | 827,748 | 405,649 | 767,114 |
| 64 | 546,798 | 622,454 | 849,036 | 869,823 | 892,148 | 453,326 | 880,644 |
| 1,024 | 620,295 | 731,763 | 900,690 | 959,020 | 977,404 | 449,324 | 878,016 |
| 64 | 547,051 | 618,864 | 850,420 | 870,556 | 891,724 | 455,028 | 882,742 |
| 16 | 440,702 | 424,124 | 787,529 | 814,964 | 832,338 | 402,231 | 760,766 |

The ordinary send cache gained 12.54% over R345c across the whole ramp.
In the last phase, with 1,008 sockets idle, it lost 3.65% [−5.33%, −0.82%].
R11 gained 53.73% [53.29%, 54.34%] across the ramp. R13 gained 2.03%
[1.55%, 2.29%] over R12 on this changing load.

## Measurement boundaries

The samples contain 218,767,360 checked timed responses over eleven series.
Each series discarded an initial round and rotated the server order in ten
measured rounds. Each client primed every connection before starting the
clock. The short and long samples use different durations. Compare variants
within the same series. Executable hashes capture rebuilds between trials.
The last run rebuilt every native variant against the same source revision.
An empty string in an early R345c flag list denotes no optional stages.

Rates, CPU times, peak RSS and percentiles are marginal medians. Relative
changes are medians of paired per-round ratios. Brackets give 95% bootstrap
intervals with 5,000 resamples and seed 14791. The same host and observations
informed the choice of variants. Small differences need independent replication.

The host ran macOS 26.6.2 arm64, rustc 1.100.0 and Apple Clang 21.0.0.
These tests use local Unix socket pairs and in-memory state. The environment
denied listener creation in both TCP tests. No result here covers TCP,
PostgreSQL, Linux, a multi-owner deployment or arbitrary async programs.
