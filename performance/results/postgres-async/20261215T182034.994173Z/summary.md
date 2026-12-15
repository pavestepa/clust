# Async Todo with PostgreSQL

Status **complete**. Each server uses 16 PostgreSQL sessions. 4096 measured CRUD cycles per sample. Medians across verified samples.

Native Clust uses its continuation scheduler, kqueue and Clust HTTP handlers. The other variants use Tokio and Hyper. Each server runs one owner thread and uses the same SQL, pool size and load generator. RSS excludes client and database.

| Connections | Variant | Samples | Req/s | p50 µs | p95 µs | p99 µs | Peak RSS MiB |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Rust Axum | 7 | 19049.9 | 55.7 | 72.2 | 131.7 | 9.16 |
| 1 | Rust Hyper | 7 | 20434.2 | 54.4 | 66.7 | 72.7 | 8.97 |
| 1 | Clust COLI | 7 | 19715.8 | 55.0 | 68.4 | 85.7 | 8.98 |
| 1 | Clust PURO | 7 | 19871.2 | 54.7 | 67.7 | 88.3 | 8.98 |
| 1 | Assembly ARM64 | 7 | 19795.0 | 54.7 | 67.9 | 82.3 | 8.91 |
| 1 | Native Clust COLI | 7 | 15826.9 | 67.2 | 81.0 | 104.4 | 8.27 |
| 1 | Native Clust PURO | 7 | 15882.7 | 66.7 | 80.2 | 100.9 | 8.30 |
| 16 | Rust Axum | 7 | 104434.6 | 147.9 | 223.0 | 262.9 | 9.69 |
| 16 | Rust Hyper | 7 | 108859.8 | 140.8 | 225.4 | 263.4 | 9.53 |
| 16 | Clust COLI | 7 | 108756.4 | 141.8 | 223.4 | 267.8 | 9.56 |
| 16 | Clust PURO | 7 | 109163.4 | 141.0 | 222.4 | 262.0 | 9.58 |
| 16 | Assembly ARM64 | 7 | 106327.9 | 140.5 | 229.2 | 283.5 | 9.50 |
| 16 | Native Clust COLI | 7 | 96556.7 | 152.5 | 250.9 | 315.1 | 8.58 |
| 16 | Native Clust PURO | 7 | 106126.4 | 145.4 | 226.5 | 275.3 | 8.61 |
| 64 | Rust Axum | 7 | 101997.1 | 605.1 | 757.7 | 834.8 | 11.44 |
| 64 | Rust Hyper | 7 | 109487.1 | 552.6 | 706.6 | 953.3 | 11.28 |
| 64 | Clust COLI | 7 | 106984.4 | 596.8 | 724.6 | 836.4 | 11.31 |
| 64 | Clust PURO | 7 | 112184.8 | 551.6 | 711.0 | 1044.2 | 11.33 |
| 64 | Assembly ARM64 | 7 | 116134.5 | 541.4 | 682.8 | 796.0 | 11.23 |
| 64 | Native Clust COLI | 7 | 116241.6 | 540.8 | 660.5 | 754.0 | 9.11 |
| 64 | Native Clust PURO | 7 | 113923.7 | 548.1 | 697.4 | 1020.6 | 9.14 |
| 256 | Rust Axum | 7 | 105522.1 | 2391.2 | 2766.3 | 3521.7 | 17.11 |
| 256 | Rust Hyper | 7 | 112966.4 | 2236.0 | 2678.0 | 3134.6 | 16.73 |
| 256 | Clust COLI | 7 | 97074.1 | 2372.8 | 3550.9 | 4164.8 | 16.86 |
| 256 | Clust PURO | 7 | 112822.4 | 2256.9 | 2694.6 | 2868.0 | 16.86 |
| 256 | Assembly ARM64 | 7 | 115579.4 | 2210.8 | 2646.8 | 2810.7 | 16.72 |
| 256 | Native Clust COLI | 7 | 107961.1 | 2319.9 | 2844.8 | 4972.3 | 10.53 |
| 256 | Native Clust PURO | 7 | 109295.0 | 2280.4 | 2734.3 | 3591.3 | 10.52 |
| 1024 | Rust Axum | 7 | 101617.5 | 9897.9 | 11521.8 | 13431.6 | 40.02 |
| 1024 | Rust Hyper | 7 | 108754.6 | 9328.1 | 11339.4 | 11693.5 | 39.73 |
| 1024 | Clust COLI | 7 | 103107.5 | 9729.6 | 12647.7 | 16543.5 | 39.69 |
| 1024 | Clust PURO | 7 | 106440.2 | 9555.6 | 11269.6 | 12085.8 | 39.81 |
| 1024 | Assembly ARM64 | 7 | 109947.4 | 9296.4 | 11626.5 | 12519.5 | 39.55 |
| 1024 | Native Clust COLI | 7 | 111579.5 | 9092.4 | 10784.2 | 11562.5 | 16.03 |
| 1024 | Native Clust PURO | 7 | 113404.6 | 8915.6 | 10988.5 | 15818.6 | 16.06 |
