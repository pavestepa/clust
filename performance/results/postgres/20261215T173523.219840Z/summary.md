# Todo HTTP comparison

Status **complete**. Transport tcp. Storage PostgreSQL.

One outstanding request, 82 warm-up requests, 10414 measured requests per sample. Medians across completed samples.

| Implementation | Samples | Req/s | p50 µs | p95 µs | p99 µs | Peak RSS MiB | CPU ms | Binary KiB | Build ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Clust COLI | 5 | 21916 | 41.834 | 56.083 | 61.208 | 7.98 | 115.67 | 68.1 | 1102.0 |
| Clust PURO | 5 | 21547 | 41.792 | 58.958 | 65.792 | 8.02 | 116.57 | 68.1 | 571.0 |
| Assembly ARM64 | 5 | 22150 | 41.250 | 56.042 | 61.042 | 6.98 | 111.51 | 51.2 | 47.1 |
| Rust Axum | 5 | 19342 | 45.583 | 67.125 | 77.500 | 9.53 | 179.95 | 1774.5 | 21272.0 |
| Rust Hyper | 5 | 20287 | 44.083 | 62.209 | 67.083 | 9.16 | 160.02 | 1332.8 | 10388.3 |

CPU time and peak RSS cover the service process including startup and warm-up. They exclude PostgreSQL and the load generator. Throughput includes client validation. Request latency ends before validation. Build times are individual local invocations and depend on the build cache.

Each service uses one blocking libpq session and a temporary table. PostgreSQL generates response JSON. The run does not measure durable writes.

The assembly control accepts only trusted canonical input and does less validation.
