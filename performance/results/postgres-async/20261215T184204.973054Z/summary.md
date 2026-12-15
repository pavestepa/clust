# Async Todo with PostgreSQL

Status **complete**. Each server uses 16 PostgreSQL sessions. 4096 measured CRUD cycles per sample. Medians across verified samples.

Paired native comparison on kqueue. Baseline uses the supplied executable. Native Clust uses the current build. Both use the same generator and database. RSS covers only the server process.

| Connections | Variant | Samples | Req/s | p50 µs | p95 µs | p99 µs | Peak RSS MiB |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Baseline COLI | 8 | 15998.0 | 67.5 | 80.5 | 89.9 | 8.27 |
| 1 | Baseline PURO | 8 | 15870.1 | 67.7 | 81.0 | 89.5 | 8.28 |
| 1 | Native Clust COLI | 8 | 20062.6 | 55.4 | 67.4 | 83.9 | 8.33 |
| 1 | Native Clust PURO | 8 | 20838.7 | 52.5 | 65.7 | 72.9 | 8.31 |
| 16 | Baseline COLI | 8 | 106174.3 | 145.4 | 226.5 | 280.4 | 8.56 |
| 16 | Baseline PURO | 8 | 104515.8 | 146.9 | 232.0 | 287.8 | 8.59 |
| 16 | Native Clust COLI | 8 | 108477.5 | 139.8 | 236.0 | 305.8 | 8.48 |
| 16 | Native Clust PURO | 8 | 110212.7 | 138.8 | 225.0 | 267.5 | 8.52 |
| 64 | Baseline COLI | 8 | 116665.1 | 541.4 | 664.1 | 741.0 | 9.13 |
| 64 | Baseline PURO | 8 | 116178.3 | 540.2 | 673.8 | 736.7 | 9.07 |
| 64 | Native Clust COLI | 8 | 118226.4 | 531.8 | 673.7 | 770.8 | 8.98 |
| 64 | Native Clust PURO | 8 | 121175.9 | 519.6 | 658.4 | 769.8 | 8.99 |
| 256 | Baseline COLI | 8 | 115250.5 | 2207.0 | 2618.6 | 3240.0 | 10.48 |
| 256 | Baseline PURO | 8 | 112075.7 | 2223.2 | 2746.2 | 3294.6 | 10.49 |
| 256 | Native Clust COLI | 8 | 111290.1 | 2277.2 | 3003.2 | 3418.3 | 10.42 |
| 256 | Native Clust PURO | 8 | 116573.9 | 2158.9 | 2690.5 | 3339.4 | 10.42 |
| 1024 | Baseline COLI | 8 | 114877.3 | 8866.8 | 10502.0 | 11333.4 | 16.07 |
| 1024 | Baseline PURO | 8 | 112806.9 | 8936.5 | 10910.5 | 11459.9 | 16.05 |
| 1024 | Native Clust COLI | 8 | 117355.3 | 8625.6 | 10266.7 | 12032.7 | 16.02 |
| 1024 | Native Clust PURO | 8 | 118365.5 | 8487.7 | 10967.9 | 12252.2 | 16.00 |
