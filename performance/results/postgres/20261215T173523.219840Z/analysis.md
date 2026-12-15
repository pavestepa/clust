# PostgreSQL Todo benchmark analysis

COLI reached 21,916 requests/s, 1.1% below the assembly control, 8.0% above standalone Hyper and 13.3% above Axum. Both Clust builds outperformed both Rust servers on throughput in every paired round. COLI used 27.7% less process CPU time per sample than Hyper and 35.7% less than Axum. The CPU measurement includes startup and warm-up and excludes the database and client.

PURO lost four of five throughput pairs to COLI. Its median throughput was 1.7% lower and its median p99 was 7.5% higher. The two p50 values differed by only 0.042 µs. Every implementation had its lowest throughput in the first round. Excluding that round as a sensitivity check reduces the PURO throughput gap to 0.8%. Keep COLI as the default for this path pending more evidence.

## Breakdown by operation

Each cell gives p50 / p99 in microseconds. The figures are medians of five per-round nearest-rank percentiles. The request sequence was reconstructed from the verified corpus, dropping the first 82 requests per round. Each list operation returns 16 rows.

| Operation | Count per round | ARM64 | COLI | PURO | Hyper | Axum |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| POST | 2032 | 40.29 / 61.54 | 41.33 / 61.12 | 41.38 / 65.88 | 43.17 / 67.29 | 45.08 / 77.50 |
| GET item 200 | 2032 | 35.88 / 52.96 | 36.38 / 52.96 | 36.50 / 58.04 | 38.38 / 57.79 | 40.00 / 67.08 |
| PATCH done | 2032 | 43.21 / 64.29 | 44.04 / 63.42 | 44.00 / 67.58 | 45.75 / 68.79 | 47.54 / 82.38 |
| PATCH title | 2032 | 41.88 / 61.96 | 42.75 / 62.29 | 42.75 / 65.96 | 44.50 / 67.96 | 46.00 / 76.58 |
| GET list | 127 | 49.62 / 68.25 | 51.92 / 71.46 | 52.04 / 78.67 | 51.71 / 75.58 | 54.88 / 90.04 |
| DELETE | 2032 | 37.92 / 58.38 | 38.21 / 57.46 | 38.29 / 61.58 | 40.25 / 61.50 | 41.46 / 70.67 |
| GET item 404 | 127 | 35.21 / 53.00 | 35.83 / 50.17 | 36.33 / 56.79 | 37.42 / 56.17 | 39.00 / 65.79 |

The p99 gap spans multiple operations. The two least frequent operations have only 127 samples per round, so their p99 is sensitive to individual outliers. The measurements do not isolate a cause.

## Scope and reproducibility

- [Summary](summary.md), [individual samples](samples.csv) and [run metadata](results.json) cover revision `3475e8cd9b1037231ff2ed6aa5ab06c98326a088`. The benchmark checkout resolved Axum 0.8.9, Hyper 1.13.1 and Tokio 1.54.2. The recorded PostgreSQL client toolchain was 16.15.
- Verified 25 latency traces with 260,350 timed requests in total. Recomputed all three percentiles and medians, checked sample order, corpus, SQL adapter and executable hashes against the recorded data.
- The client issued one request at a time over loopback HTTP/1.1. All variants used blocking libpq, a private database with session-local tables and SQL-generated JSON. Assembly accepted the trusted canonical grammar. This run cannot establish maximum concurrent capacity, durable write cost or async scheduler performance.
- Build times were single observations under different cache conditions. Use separate clean and incremental build trials for compiler comparisons.
- Next isolate application overhead with paired runs against a fixed-response driver and real PostgreSQL, then vary concurrent connections using equivalent connection pools. Measure application and database CPU separately.
