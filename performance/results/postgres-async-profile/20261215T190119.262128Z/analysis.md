# Native latency profile with PostgreSQL

At 1,024 concurrent HTTP clients, native PURO spent **12.23 of 12.58 ms** waiting for a PostgreSQL session in the slowest 1% of requests. The driver took **6.63 µs** on average from observed PostgreSQL readiness to callback entry for those same requests. Both modes kept nearly all 16 sessions occupied. A queue of this size amplifies even a short slowdown in servicing the occupied sessions.

## Where the latency accumulated

Each sample contributes its 287 slowest client requests. The times below are means for that same subset across eight rounds. The share divides total pool time by total client time in the subset. The client p99 column is the median of the eight per-round p99 values. PG wait covers the interval from requesting socket readiness to observing it, including database work during the wait. PG dispatch covers the subsequent delay before the libpq callback.

| Mode | Clients | Client p99 ms | Slowest 1% mean ms | Pool ms | Pool share | PG wait µs | PG dispatch µs |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| PURO | 1 | 0.071 | 0.118 | 0.000 | 0.00% | 70.14 | 0.36 |
| PURO | 16 | 0.341 | 0.649 | 0.000 | 0.00% | 428.83 | 15.04 |
| PURO | 64 | 0.776 | 1.378 | 0.810 | 58.79% | 333.76 | 7.91 |
| PURO | 256 | 2.793 | 3.031 | 2.540 | 83.80% | 178.06 | 6.25 |
| PURO | 1,024 | 12.114 | 12.576 | 12.227 | 97.23% | 203.21 | 6.63 |
| COLI | 1 | 0.073 | 0.134 | 0.000 | 0.00% | 80.19 | 0.37 |
| COLI | 16 | 0.271 | 0.397 | 0.000 | 0.00% | 273.85 | 9.45 |
| COLI | 64 | 0.862 | 1.208 | 0.615 | 50.89% | 260.75 | 8.27 |
| COLI | 256 | 3.544 | 3.749 | 3.232 | 86.21% | 194.61 | 8.26 |
| COLI | 1,024 | 10.650 | 12.842 | 12.445 | 96.90% | 185.66 | 7.93 |

Neither mode queued for a session at 1 or 16 clients. At 1,024 clients each mode queued 229,248 of 229,376 requests. In every round the pool accounted for at least 96% of the slowest 1% by duration in both modes. The PURO pool share across **all** requests was 96.75% at 1,024 clients.

## What kept the sessions occupied

Each request holds a slot from assignment through handoff dispatch, active libpq work, socket waits and PG dispatch. The table shows medians of eight round means for PURO. Mean queue length and occupied slots are the sums of the corresponding durations divided by the round's measured elapsed time. These estimates reflect the closed-loop workload and include ramp-up and drain within the timed interval.

| Clients | Mean waiting clients | Mean occupied slots | Hold µs | Handoff µs | PG active µs | PG wait µs | PG dispatch µs |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 0.00 | 0.70 | 33.82 | 0.00 | 2.30 | 31.35 | 0.12 |
| 16 | 0.00 | 9.56 | 94.36 | 0.00 | 2.80 | 85.85 | 5.75 |
| 64 | 33.66 | 15.97 | 135.23 | 11.13 | 2.69 | 112.88 | 8.63 |
| 256 | 225.23 | 15.99 | 135.01 | 11.26 | 2.59 | 112.49 | 8.65 |
| 1,024 | 977.13 | 15.99 | 136.73 | 11.68 | 2.54 | 113.81 | 8.54 |

At 1,024 clients a slot was held for about 137 µs on average. About 114 µs of that interval elapsed waiting for observed PG readiness. No sample recorded a PG write wait. Handoff and PG dispatch also occupy the session, so their small direct contribution to an individual request can affect the clients behind it.

## Spikes at 1,024 clients

PURO recorded 446 requests above 15 ms. Of those, 445 occurred in the third measured cycle of round 6 and one in round 8. All 6,891 COLI requests above 15 ms occurred in round 4, in cycles 3 and 4. Each cycle includes all seven operations for each client. The comparisons below use all 7,168 requests at the indicated cycle position. The reference is the median of that cycle's means in the other seven rounds of the same mode.

| Mode and cycle | Round | Pool ms | Slot hold µs | PG wait µs | Handoff µs | PG dispatch µs | Over 15 ms |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| PURO cycle 3 | Other rounds | 8.44 | 135.73 | 113.08 | 11.45 | 8.95 | 0 |
| PURO cycle 3 | 6 | 11.06 | 180.45 | 148.06 | 19.90 | 9.63 | 445 |
| COLI cycle 3 | Other rounds | 8.53 | 137.32 | 113.53 | 11.97 | 9.41 | 0 |
| COLI cycle 3 | 4 | 12.77 | 210.65 | 169.49 | 26.60 | 10.06 | 2,009 |
| COLI cycle 4 | Other rounds | 8.41 | 133.71 | 111.25 | 11.42 | 8.07 | 0 |
| COLI cycle 4 | 4 | 15.73 | 252.67 | 199.54 | 35.79 | 11.62 | 4,882 |

The largest change in slot holding time in these cycles came from the PG wait interval. The trace cannot separate database execution, transport, driver admission and delayed polling within that interval. Request positions are local to each connection, so these cycles give ordering rather than synchronized timestamps.

PURO p99 also varied with run order at 1,024 clients. Its median was 14.07 ms when it ran first and 10.39 ms when it ran second. Each position has only four samples and coincides with round parity. The isolated spikes and this ordering effect limit conclusions about the compiler modes.

## Next experiment

At fixed load, rotate pool sizes of 8, 16 and 32 across rounds with both modes. Compare uninstrumented throughput and p99 alongside profiled slot holding time and queue length. A larger pool may increase database contention. Keep 16 as the default until a controlled comparison shows a benefit. To isolate the PG wait further, measure driver admission and poll timing alongside PostgreSQL statement execution.

## Verification

The [profile procedure](../../../todo/README.md#native-latency-profile) used macOS 26.6.2 arm64, kqueue and PostgreSQL 16.15. Recomputed all 80 samples from 2,293,760 measured request records and checked the schedule, [results.json](results.json), [samples.csv](samples.csv) and both local binary hashes. The [summary](summary.md) lists all components. Instrumentation adds time and storage overhead.

The signed client-minus-server residual was negative for 432 requests (0.019%), including eight in the slowest subsets. The largest inversion was 54.21 µs. The server records completion after the send syscall, so the client may finish before that timestamp. All records were retained.
