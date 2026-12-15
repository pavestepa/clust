# PURO layouts, async frames and Todo replay on ARM64

Revision `9da5e8811abf09a5f05c24ded6f066d92fbc35cd`, macOS ARM64, Apple Clang 21.0.0. PURO remains opt-in. The primary metrics are elapsed time and child frame allocation count for the async test, copy sites for the tuple test, elapsed time for batched replay, and client p99 for individual requests. The runs below followed the workspace tests. Earlier samples taken during other tests are retained separately.

## One million sequential suspending calls

The [child test](../../../bench/puro/child.cl) calls a direct scalar leaf that yields once, resumes and returns the incremented argument. Both modes assert the final count. [Raw samples](async.json) contain 20 paired runs, alternating the first process after one warm-up per mode. Times include process startup. A separate [allocation probe](../../../bench/puro/allocation_probe.c) instruments only the emitted module's calloc calls. The scheduler and system libraries are outside the counter.

| Mode | Median ms | Range ms | Median peak RSS bytes | Child allocations | Cumulative bytes requested |
| --- | ---: | ---: | ---: | ---: | ---: |
| COLI | 36.368 | 35.067–43.097 | 1,720,320 | 1,000,000 | 48,000,000 |
| PURO | 16.285 | 15.337–34.770 | 1,703,936 | 0 | 0 |

PURO was faster in 20 of 20 pairs. The ratio of medians was 2.23. A single reusable slot in the parent replaces sequential child allocations. The older frames were freed on each return, so 48 MB of cumulative allocation traffic corresponds to very little peak memory. Larger, owned, recursive and spawned activations have different lifetimes.

The [field test](../../../bench/puro/fields.cl) forwards four i64 fields through two functions and reads one. PURO reduced explicit memcpy sites from four to zero in emitted IR. Clang at -O3 removed all four sites in the baseline as well. This fixture establishes the representation change. It supplies no runtime speedup evidence.

## Todo results

[Replay samples](replay.json) cover 10,496 requests per process, one warm-up and 21 measured rounds with rotating order. All statuses and JSON values matched the reference model. The two Clust variants and the assembly implementation also emitted identical response bytes.

| Mode | Median ms | Range ms | Requests/s | Median peak RSS bytes | Binary bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| COLI | 6.867 | 6.547–7.660 | 1,528,469 | 1,818,624 | 68,904 |
| PURO | 5.890 | 5.583–7.544 | 1,782,003 | 1,818,624 | 68,856 |
| AArch64 control | 6.179 | 5.853–6.818 | 1,698,657 | 1,687,552 | 33,512 |
| Prebuilt Tokio + Serde replay | 9.284 | 8.735–10.260 | 1,130,547 | 2,473,984 | 824,080 |

PURO reduced median replay time by 14.2% and won 20 of 21 pairs against COLI. The service uses the previously implemented byte plans. It does not exercise async child frames. Both Clust builds still issued 39 vector allocation requests totaling 535,024 bytes with 271,616 peak live bytes and zero left at exit. The assembly accepts a narrower canonical grammar. The prebuilt Rust replay executable had SHA-256 `b68d5b35539d44f1538d118bfd7162ec81efb9627bb46485fcbed7004405862f`. It omits HTTP frameworks.

Across five measured Clust builds, median clean time went from 642.956 to 674.552 ms (+4.9%) and edit time from 640.188 to 665.982 ms (+4.0%). This passes the Clust-only +50% budget. Equivalent Rust build ratios remain unmeasured.

[Six paired runs over pipes](pipes.json) used one outstanding request and excluded the first 82 requests per process. Median p50/p99 went from 6.063/12.459 µs to 5.938/12.375 µs. A p99 difference below 1% is inconclusive. Client throughput including validation was 104,361 versus 105,304 requests/s.

The [earlier async](async-background.json), [batched](replay-background.json) and [single-request](pipes-background.json) samples overlapped workspace tests. The async medians were 38.352 and 17.097 ms. Batched medians were 7.105 and 6.222 ms. The single-request median throughput fell from 68,177 to 61,011 requests/s with large variation. This sensitivity to background work limits conclusions about latency.

## Reproduction and missing controls

From the repository root, use the following commands. The Rust replay can also be supplied with `--prebuilt-replay PATH` in place of `--rust-replay`.

```sh
python3 -B performance/bench/puro/measure.py
python3 -B performance/todo/bench.py --samples 5 --replay-samples 21 --rust-replay
python3 -B performance/todo/compare.py --clust-only --pipes --samples 6
```

The [full comparison commands](../../../todo/README.md#paired-axum-hyper-and-postgresql-runs) require TCP, Cargo dependencies and PostgreSQL. This environment rejected socket bind and PostgreSQL shared memory creation and could not resolve the Cargo registry. Both Clust PostgreSQL binaries compiled and linked with libpq. A transcript driver verified 164 calls and two rejected bodies per mode. The shared Rust handler was checked separately with and without its database feature. No Axum, standalone Hyper, TCP or live PostgreSQL throughput is reported.
