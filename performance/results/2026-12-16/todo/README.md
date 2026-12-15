# Todo replay, 16 December 2026

This initial run predates the [buffered follow-up](../todo-bytes/README.md). **No repeatable application speedup in this run.** PURO won 6 of 13 paired rounds. Its median elapsed time was 2.9% lower, with overlapping ranges and unchanged vector allocation behavior. Keep the planner opt-in. The checked service selected LLVM inlining for two byte predicates, `matchesAt` and `field`. The wrapping reduction rule did not run on the service.

## Measured controls

[Raw samples](samples.json) record the base revision, working source hash, input digest, platform, compiler, binary sizes, time in milliseconds and peak RSS in bytes for each run. Each pair is [elapsed milliseconds, peak RSS bytes]. The machine ran macOS arm64 with Apple Clang 21. The working tree includes the PURO changes on top of the recorded revision.

The [driver](../../../todo/bench.py) compared one warm-up and 13 timed processes per variant with rotating order, input and output redirected to files. Each process handled the same 10,496 requests (1,225,196 input bytes), using 16 KiB stream buffers. Timing includes process startup and I/O. The driver verified status, JSON values, content type and body framing outside timing. The corpus creates 2,048 records with Unicode and escaped titles, reads them individually, updates both fields, lists each group, deletes the records and reads a missing ID. Rates are replay throughput, not TCP requests per second.

| Variant | Median ms | Range ms | Requests/s | Median peak RSS bytes | Executable bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| Clust COLI | 11.650 | 10.936–12.642 | 900,944 | 1,769,472 | 68,296 |
| Clust PURO | 11.314 | 10.845–15.327 | 927,700 | 1,785,856 | 68,264 |
| Tokio + Serde replay | 9.370 | 8.830–10.918 | 1,120,171 | 2,457,600 | 824,080 |
| AArch64 canonical replay | 6.138 | 5.687–7.809 | 1,710,003 | 1,687,552 | 33,512 |

The Rust and assembly controls accept narrower inputs. Assembly relies on trusted framing, static storage and a direct copy loop. The Rust replay uses a specialized HTTP reader and the same domain code as the Axum server. Its offline build used the repository's existing dependency versions and the locally extracted bytes 1.12.2 source. The Cargo registry was unreachable and Axum/Hyper were absent, so their build and runtime remain unverified. Loopback bind returned EPERM. The [full comparison commands](../../../todo/README.md) include these missing gates.

## Single-request latency

The [latency driver](../../../todo/latency.py) sent one request at a time over pipes, flushing after each response. These [separate measurements](latency.json) include Python scheduling and transport overhead. The first 82 requests were excluded, leaving 10,414 observations per process. One run per variant is exploratory.

| Variant | p50 µs | p99 µs |
| --- | ---: | ---: |
| COLI | 6.750 | 11.750 |
| PURO | 6.625 | 11.625 |
| Tokio + Serde replay | 20.125 | 29.000 |
| AArch64 | 5.792 | 11.125 |

## Build and memory budget

Both builds used the same prebuilt compiler and C adapter, release mode, overflow checks on and Clang -O3. Clean removes the output IR and executable. Edit changes the creation limit and rebuilds the same file. Clust currently rebuilds this whole application. Each timing sums frontend and Clang through link. Peak build RSS is the larger reported peak of the two commands.

| Median | COLI | PURO | Change |
| --- | ---: | ---: | ---: |
| Clean ms | 660.182 | 691.856 | +4.8% |
| Edit ms | 657.278 | 678.763 | +3.3% |
| Clean peak RSS bytes | 63,569,920 | 65,536,000 | +3.1% |

Both modes pass the 1.50× Clust ceiling. The equivalent Rust build gate is open. An untimed [vector probe](../../../todo/allocations.c) replaced allocator calls in the application IR only. Both variants requested 44 allocations or resizes, 527,084 bytes cumulatively, 263,552 peak live requested bytes and zero outstanding bytes at exit. These four numbers form the vector in the sample file. They exclude allocator metadata, the transport, stack and library allocations.

As a separate compiler control, [reduce.cl](../../../bench/puro/reduce.cl) with overflow checks off returned 12226584095470319872 in both native runs. The ordinary optimized IR had one 64-element i64 stack allocation. PURO removed it. That is a 512-byte logical stack object, with no demonstrated heap saving. The next application experiment should isolate byte transport cost from parsing and JSON serialization.
