# Native Clust scheduler and kqueue with PostgreSQL

At one HTTP connection, native PURO gained 31.3% in throughput and cut median latency by 15.2 µs. At 1,024 connections throughput rose by 4.9%, with a 6.9% increase in median p99. Peak server RSS stayed close to 16 MiB at that load.

## Paired results

Each row compares the previous and current native builds in the same compiler mode. Values are medians of eight rounds. Percent changes compare medians. Wins count rounds with higher throughput or lower p99 for the new build at the same concurrency.

| Mode | Clients | Req/s before | Req/s after | Change | Wins | p99 before µs | p99 after µs | Change | Wins |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| PURO | 1 | 15,870 | 20,839 | +31.3% | 8/8 | 89.5 | 72.9 | -18.6% | 6/8 |
| PURO | 16 | 104,516 | 110,213 | +5.5% | 6/8 | 287.8 | 267.5 | -7.1% | 4/8 |
| PURO | 64 | 116,178 | 121,176 | +4.3% | 8/8 | 736.7 | 769.8 | +4.5% | 4/8 |
| PURO | 256 | 112,076 | 116,574 | +4.0% | 5/8 | 3,294.6 | 3,339.4 | +1.4% | 5/8 |
| PURO | 1,024 | 112,807 | 118,366 | +4.9% | 7/8 | 11,459.9 | 12,252.2 | +6.9% | 4/8 |
| COLI | 1 | 15,998 | 20,063 | +25.4% | 8/8 | 89.9 | 83.9 | -6.6% | 5/8 |
| COLI | 16 | 106,174 | 108,478 | +2.2% | 5/8 | 280.4 | 305.8 | +9.1% | 2/8 |
| COLI | 64 | 116,665 | 118,226 | +1.3% | 5/8 | 741.0 | 770.8 | +4.0% | 4/8 |
| COLI | 256 | 115,250 | 111,290 | -3.4% | 4/8 | 3,240.0 | 3,418.3 | +5.5% | 4/8 |
| COLI | 1,024 | 114,877 | 117,355 | +2.2% | 8/8 | 11,333.4 | 12,032.7 | +6.2% | 3/8 |

PURO throughput improved at every tested concurrency. COLI lost 3.4% at 256 clients, splitting the eight rounds evenly. Both modes improved throughput in all eight rounds at one connection.

## Latency at one connection

PURO p50 fell from 67.7 to 52.5 µs. The reduction covered every operation. Each cell below uses the median of eight per-round p50 values for that position in the CRUD cycle.

| Step | PURO before µs | PURO after µs | Saved µs |
| --- | ---: | ---: | ---: |
| Insert | 71.2 | 55.5 | 15.8 |
| Read after insert | 46.5 | 32.9 | 13.5 |
| Update done | 74.0 | 58.9 | 15.0 |
| Update title | 74.3 | 59.1 | 15.2 |
| Read after updates | 46.6 | 32.8 | 13.7 |
| Delete | 72.5 | 57.0 | 15.5 |
| Read missing | 46.2 | 31.7 | 14.5 |

## Tail latency at 1,024 connections

PURO p50 improved from 8.94 to 8.49 ms. The two builds each had lower p99 in four rounds. All 2,310 requests above 15 ms in the new PURO build occurred in round 2, in the third and fourth measured cycles. The baseline had 14,647 such requests, concentrated in rounds 4 and 7. A few severe stalls can change the total count substantially while having little effect on the median of eight p99 values.

| Round | PURO before p99 ms | PURO after p99 ms | Above 15 ms before | Above 15 ms after |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 10.75 | 11.64 | 0 | 0 |
| 2 | 14.04 | 19.70 | 0 | 2,310 |
| 3 | 11.85 | 10.07 | 0 | 0 |
| 4 | 26.03 | 12.87 | 13,743 | 0 |
| 5 | 11.07 | 14.13 | 0 | 0 |
| 6 | 10.96 | 9.93 | 0 | 0 |
| 7 | 18.95 | 10.18 | 904 | 0 |
| 8 | 10.42 | 13.83 | 0 | 0 |

The [previous run](../20261215T182034.994173Z/analysis.md) showed early spikes. In this run neither PURO build recorded a request above 15 ms in the first measured cycle at 1,024 clients. Longer warm-up alone would miss the later stalls. The next measurement should separate time waiting for a database session, database I/O and delay from socket readiness to task execution. End-to-end samples alone cannot attribute the stalls.

## Server cost

CPU time includes startup and warm-up. Compare builds at equal concurrency because each client performs one warm-up cycle. Peak RSS excludes the generator and PostgreSQL.

| Mode | Clients | CPU before ms | CPU after ms | Change | RSS before MiB | RSS after MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| PURO | 1 | 413.6 | 353.7 | -14.5% | 8.28 | 8.31 |
| PURO | 16 | 267.4 | 253.2 | -5.3% | 8.59 | 8.52 |
| PURO | 64 | 253.8 | 244.9 | -3.5% | 9.07 | 8.99 |
| PURO | 256 | 270.8 | 259.7 | -4.1% | 10.49 | 10.42 |
| PURO | 1,024 | 322.7 | 301.2 | -6.7% | 16.05 | 16.00 |
| COLI | 1 | 416.5 | 362.6 | -12.9% | 8.27 | 8.33 |
| COLI | 16 | 265.4 | 255.3 | -3.8% | 8.56 | 8.48 |
| COLI | 64 | 253.7 | 245.7 | -3.2% | 9.13 | 8.98 |
| COLI | 256 | 266.6 | 261.8 | -1.8% | 10.48 | 10.42 |
| COLI | 1,024 | 319.3 | 306.4 | -4.0% | 16.07 | 16.02 |

## Verification and scope

The [paired run](../../../todo/README.md#paired-native-runtime-builds) used macOS 26.6.2 on arm64, kqueue, PostgreSQL 16.15 and a pool of 16 sessions. Each variant occupied each run position twice. Each sample measured 4,096 cycles of seven requests after warm-up. The comparison covers both native builds as a whole. It cannot isolate individual scheduler changes or establish a ranking against other servers.

Recomputed all 160 samples from the per-connection timings (4,587,520 timed requests). Request counts, schedule, elapsed time, throughput, nearest-rank percentiles and resource fields match [results.json](results.json) and [samples.csv](samples.csv). The three executable hashes match the local binaries. The baseline SHA-256 also matches the native server recorded in the previous run. See the [full summary](summary.md) for p50 and p95 at every concurrency.
