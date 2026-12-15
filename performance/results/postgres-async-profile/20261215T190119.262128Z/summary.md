# Async Todo with PostgreSQL

Status **complete**. Each server uses 16 PostgreSQL sessions. 4096 measured CRUD cycles per sample. Medians across verified samples.

Instrumented native kqueue builds only. Server RSS includes trace buffers. Server CPU includes report serialization after clients disconnect. Use uninstrumented builds for performance rankings.

| Connections | Variant | Samples | Req/s | p50 µs | p95 µs | p99 µs | Peak RSS MiB |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Native Clust COLI | 8 | 20381.1 | 53.6 | 66.8 | 72.6 | 11.09 |
| 1 | Native Clust PURO | 8 | 20562.9 | 52.9 | 65.8 | 70.8 | 11.08 |
| 16 | Native Clust COLI | 8 | 108798.2 | 141.3 | 226.1 | 271.5 | 11.26 |
| 16 | Native Clust PURO | 8 | 103608.2 | 145.3 | 254.9 | 341.1 | 11.23 |
| 64 | Native Clust COLI | 8 | 108663.9 | 570.7 | 762.2 | 862.0 | 11.82 |
| 64 | Native Clust PURO | 8 | 118181.6 | 528.9 | 665.9 | 776.0 | 11.74 |
| 256 | Native Clust COLI | 8 | 116718.7 | 2158.1 | 2600.7 | 3544.1 | 13.42 |
| 256 | Native Clust PURO | 8 | 118435.7 | 2144.7 | 2595.2 | 2792.8 | 13.42 |
| 1024 | Native Clust COLI | 8 | 117166.8 | 8694.4 | 10312.2 | 10649.8 | 19.55 |
| 1024 | Native Clust PURO | 8 | 116931.1 | 8605.5 | 10712.0 | 12113.6 | 19.58 |

## Native latency profile

Times in µs. Stage p50 and p99 are medians of per-round percentiles. PG wait includes database execution and the time until the driver observes readiness. PG queue runs from observed readiness to the libpq callback. Other queues include receive, session handoff and reply dispatch.

| Clients | Mode | Queued % | Pool p50 | Pool p99 | PG wait p50 | PG wait p99 | PG queue p50 | PG queue p99 | Other queues p99 |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Native Clust COLI | 0.0 | 0.00 | 0.00 | 37.06 | 52.56 | 0.12 | 0.25 | 0.33 |
| 1 | Native Clust PURO | 0.0 | 0.00 | 0.00 | 36.81 | 51.69 | 0.12 | 0.25 | 0.33 |
| 16 | Native Clust COLI | 0.0 | 0.00 | 0.00 | 73.33 | 196.12 | 4.96 | 17.17 | 17.46 |
| 16 | Native Clust PURO | 0.0 | 0.00 | 0.00 | 76.40 | 225.38 | 4.85 | 19.67 | 19.46 |
| 64 | Native Clust COLI | 99.8 | 299.69 | 483.90 | 117.15 | 252.92 | 8.85 | 22.08 | 97.58 |
| 64 | Native Clust PURO | 99.8 | 281.10 | 439.56 | 107.83 | 241.10 | 8.08 | 21.71 | 55.21 |
| 256 | Native Clust COLI | 99.9 | 1908.44 | 3194.92 | 113.02 | 251.29 | 8.27 | 22.69 | 62.44 |
| 256 | Native Clust PURO | 99.9 | 1899.62 | 2480.54 | 113.60 | 242.98 | 7.98 | 21.90 | 58.46 |
| 1024 | Native Clust COLI | 99.9 | 8423.69 | 10352.79 | 110.67 | 248.29 | 7.54 | 24.19 | 128.15 |
| 1024 | Native Clust PURO | 99.9 | 8365.17 | 11860.69 | 111.77 | 245.73 | 7.31 | 23.10 | 107.77 |

## Slowest 1% of client requests

Mean times for the same requests, weighted equally across rounds. Outside is the signed difference between client time and the recorded server span. The last column counts requests over 15 ms across all rounds.

| Clients | Mode | Client | Pool | PG wait | PG queue | Other queues | PG active | HTTP | Send | Outside | >15 ms |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Native Clust COLI | 134.33 | 0.00 | 80.19 | 0.37 | 0.43 | 4.88 | 1.45 | 5.97 | 41.05 | 0 |
| 1 | Native Clust PURO | 118.27 | 0.00 | 70.14 | 0.36 | 0.38 | 4.51 | 1.23 | 5.73 | 35.92 | 0 |
| 16 | Native Clust COLI | 396.95 | 0.00 | 273.85 | 9.45 | 9.86 | 3.39 | 0.83 | 15.51 | 84.05 | 0 |
| 16 | Native Clust PURO | 648.57 | 0.00 | 428.83 | 15.04 | 16.96 | 5.17 | 0.90 | 23.11 | 158.55 | 0 |
| 64 | Native Clust COLI | 1207.68 | 614.62 | 260.75 | 8.27 | 45.53 | 3.39 | 0.73 | 45.35 | 229.06 | 0 |
| 64 | Native Clust PURO | 1378.15 | 810.22 | 333.76 | 7.91 | 35.19 | 3.09 | 0.58 | 25.48 | 161.92 | 0 |
| 256 | Native Clust COLI | 3748.74 | 3231.92 | 194.61 | 8.26 | 39.31 | 3.07 | 0.86 | 17.08 | 253.63 | 0 |
| 256 | Native Clust PURO | 3030.59 | 2539.56 | 178.06 | 6.25 | 28.69 | 3.07 | 0.71 | 15.63 | 258.61 | 0 |
| 1024 | Native Clust COLI | 12842.16 | 12444.57 | 185.66 | 7.93 | 42.84 | 3.60 | 0.68 | 43.85 | 113.04 | 6891 |
| 1024 | Native Clust PURO | 12576.23 | 12227.34 | 203.21 | 6.63 | 29.72 | 2.79 | 0.50 | 20.13 | 85.92 | 446 |
