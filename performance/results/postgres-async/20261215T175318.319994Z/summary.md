# Async Todo with PostgreSQL

Status **complete**. Each server uses 16 PostgreSQL sessions. 4096 measured CRUD cycles per sample. Medians across verified samples.

One Tokio thread per process. Axum uses its router on Hyper. Hyper, Clust and ARM64 use the same Hyper transport. JSON codecs run in each target language. RSS includes the whole server process. The client and PostgreSQL are separate.

Resumed with a fresh PostgreSQL cluster after sample(s) 73.

| Connections | Variant | Samples | Req/s | p50 µs | p95 µs | p99 µs | Peak RSS MiB |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Rust Axum | 5 | 19997.4 | 55.3 | 68.0 | 73.2 | 9.17 |
| 1 | Rust Hyper | 5 | 20335.8 | 54.3 | 66.4 | 72.8 | 8.97 |
| 1 | Clust COLI | 5 | 19920.8 | 55.2 | 68.6 | 78.0 | 8.98 |
| 1 | Clust PURO | 5 | 20081.6 | 54.9 | 67.7 | 75.2 | 8.91 |
| 1 | Assembly ARM64 | 5 | 19892.6 | 54.4 | 67.5 | 89.1 | 8.86 |
| 16 | Rust Axum | 5 | 103952.7 | 148.4 | 224.5 | 264.5 | 9.55 |
| 16 | Rust Hyper | 5 | 104843.0 | 144.5 | 240.9 | 291.5 | 9.41 |
| 16 | Clust COLI | 5 | 106659.3 | 142.7 | 229.6 | 288.5 | 9.48 |
| 16 | Clust PURO | 5 | 106994.5 | 142.0 | 224.8 | 269.9 | 9.55 |
| 16 | Assembly ARM64 | 5 | 108489.8 | 140.8 | 228.0 | 275.8 | 9.34 |
| 64 | Rust Axum | 5 | 107414.0 | 586.7 | 690.5 | 750.4 | 11.00 |
| 64 | Rust Hyper | 5 | 87957.8 | 697.7 | 1085.7 | 1330.8 | 11.22 |
| 64 | Clust COLI | 5 | 113674.4 | 553.0 | 677.0 | 760.1 | 11.25 |
| 64 | Clust PURO | 5 | 114938.4 | 549.0 | 677.3 | 761.1 | 10.84 |
| 64 | Assembly ARM64 | 5 | 116972.7 | 537.9 | 683.6 | 754.4 | 10.75 |
| 256 | Rust Axum | 5 | 100525.9 | 2420.0 | 3027.2 | 4856.2 | 16.20 |
| 256 | Rust Hyper | 5 | 114943.9 | 2222.4 | 2639.2 | 2758.0 | 16.02 |
| 256 | Clust COLI | 5 | 107342.4 | 2262.8 | 2710.1 | 3774.0 | 16.12 |
| 256 | Clust PURO | 5 | 112138.6 | 2256.6 | 2700.2 | 2905.4 | 16.09 |
| 256 | Assembly ARM64 | 5 | 115433.1 | 2201.2 | 2634.0 | 2882.0 | 16.56 |
| 1024 | Rust Axum | 5 | 98722.8 | 9636.1 | 11114.4 | 13352.4 | 39.94 |
| 1024 | Rust Hyper | 5 | 109798.4 | 9192.5 | 11571.6 | 12660.0 | 39.20 |
| 1024 | Clust COLI | 5 | 111319.3 | 9228.1 | 10747.0 | 11701.5 | 39.28 |
| 1024 | Clust PURO | 5 | 112610.2 | 9076.1 | 10615.7 | 11457.1 | 37.06 |
| 1024 | Assembly ARM64 | 5 | 112282.0 | 8938.6 | 10689.5 | 12265.8 | 37.06 |
