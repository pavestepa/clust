# Async Todo with PostgreSQL

Status **complete**. Each server uses 16 PostgreSQL sessions. 4096 measured CRUD cycles per sample. Medians across verified samples.

HTTP/1.1 over loopback TCP with a private PostgreSQL cluster. Native Clust uses kqueue. Hyper and Axum use Tokio. The buffer control uses four fixed test slots on one thread. Server RSS excludes the client and database.

| Connections | Variant | Samples | Req/s | p50 µs | p95 µs | p99 µs | Peak RSS MiB |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Rust Hyper | 6 | 20251.5 | 54.6 | 66.6 | 77.1 | 8.96 |
| 1 | Rust Axum | 6 | 19151.4 | 56.3 | 70.4 | 108.0 | 9.12 |
| 1 | Native Clust COLI | 6 | 20421.6 | 53.5 | 66.5 | 80.5 | 8.33 |
| 1 | Native Clust PURO | 6 | 20927.6 | 52.6 | 65.4 | 71.2 | 8.32 |
| 1 | PURO with test buffers | 6 | 21094.1 | 52.1 | 65.3 | 73.8 | 8.27 |
| 1 | Baseline PURO | 6 | 20923.1 | 53.1 | 65.2 | 70.3 | 8.36 |
| 16 | Rust Hyper | 6 | 104513.9 | 145.8 | 245.2 | 296.7 | 9.45 |
| 16 | Rust Axum | 6 | 98598.0 | 151.1 | 242.3 | 304.9 | 9.55 |
| 16 | Native Clust COLI | 6 | 107979.2 | 141.7 | 232.5 | 283.1 | 8.53 |
| 16 | Native Clust PURO | 6 | 107791.3 | 141.2 | 235.4 | 293.5 | 8.52 |
| 16 | PURO with test buffers | 6 | 111078.8 | 138.7 | 224.1 | 267.0 | 8.42 |
| 16 | Baseline PURO | 6 | 105717.6 | 141.7 | 235.0 | 287.8 | 8.52 |
| 64 | Rust Hyper | 6 | 117135.8 | 538.9 | 666.5 | 748.0 | 11.25 |
| 64 | Rust Axum | 6 | 106221.4 | 587.6 | 703.1 | 801.7 | 11.39 |
| 64 | Native Clust COLI | 6 | 118695.1 | 525.2 | 670.8 | 904.6 | 9.00 |
| 64 | Native Clust PURO | 6 | 115401.3 | 537.6 | 727.0 | 856.6 | 9.02 |
| 64 | PURO with test buffers | 6 | 119481.2 | 517.7 | 679.4 | 825.0 | 8.84 |
| 64 | Baseline PURO | 6 | 117582.4 | 528.6 | 678.7 | 781.4 | 9.02 |
| 256 | Rust Hyper | 6 | 112859.4 | 2242.2 | 2746.8 | 3224.5 | 16.43 |
| 256 | Rust Axum | 6 | 101699.2 | 2432.3 | 2882.0 | 3738.2 | 16.90 |
| 256 | Native Clust COLI | 6 | 117417.0 | 2154.1 | 2618.2 | 2855.5 | 10.44 |
| 256 | Native Clust PURO | 6 | 118171.1 | 2142.1 | 2597.2 | 2932.7 | 10.48 |
| 256 | PURO with test buffers | 6 | 120001.6 | 2107.7 | 2553.2 | 2721.8 | 10.26 |
| 256 | Baseline PURO | 6 | 119281.8 | 2109.1 | 2540.4 | 2729.5 | 10.45 |
| 1024 | Rust Hyper | 6 | 107505.1 | 9447.2 | 11540.1 | 12799.4 | 39.27 |
| 1024 | Rust Axum | 6 | 96797.2 | 10256.5 | 13318.2 | 14998.3 | 40.08 |
| 1024 | Native Clust COLI | 6 | 115450.9 | 8841.2 | 10433.4 | 11695.6 | 15.98 |
| 1024 | Native Clust PURO | 6 | 117700.5 | 8590.3 | 10325.9 | 11997.8 | 15.98 |
| 1024 | PURO with test buffers | 6 | 109734.4 | 9222.1 | 12036.2 | 12975.8 | 15.87 |
| 1024 | Baseline PURO | 6 | 116678.3 | 8694.2 | 10744.4 | 13061.9 | 15.96 |
