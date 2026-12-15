# Todo byte plans on arm64, 16 December 2026

On the original replay, PURO took **5.873 ms** versus **6.066 ms** for the handwritten implementation and **6.739 ms** for ordinary Clust. PURO won 32 of 41 paired rounds against assembly and 40 against ordinary Clust. This brings Clust within a few percent of this specific assembly reference. It does not establish a general advantage over optimized machine code.

## What changed

Both Clust variants now use identical source with call-scoped C byte buffers. The transport scans for a four-byte delimiter supplied by Clust. It reads a body into an initialized vector and accepts whole response spans. The application still parses HTTP and JSON, validates titles and manages records. The request header reuses 8,192 initialized bytes. No external code can use spare vector capacity under the ABI contract.

PURO recognizes five bundled operations. In-range comparisons use memcmp. Moves and zero fills have a fast path when capacity and range checks succeed. The ordinary implementation handles growth and invalid ranges. The application explicitly calls these operations. The compiler does not yet infer bulk transport from arbitrary scalar FFI calls.

The [earlier run](../todo/README.md) used the same request digest, but paid for scalar I/O. Its PURO median was 11.314 ms. The change across runs includes a manual application and transport refactor. The same-run comparison against COLI isolates the planner more closely. PURO reduced median elapsed time by 12.9% relative to COLI.

## Main replay

[Raw samples](samples.json) record the source and response hashes, base revision, machine, Clang version, timings and memory. The [harness](../../../todo/bench.py) rotates process order with one warm-up, 41 replay samples and 13 build samples. Each sample stores milliseconds and peak RSS bytes. Processes read 1,225,196 bytes from a file and write responses to a file with 16 KiB stream buffers. Timing includes startup. Every response was checked against a state model. Both Clust builds and assembly also produced byte-identical streams.

| 10,496 requests | Median ms | Range ms | Replay requests/s | Median peak RSS bytes | Executable bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| Clust COLI | 6.739 | 6.427–7.956 | 1,557,501 | 1,818,624 | 68,904 |
| Clust PURO | 5.873 | 5.561–7.497 | 1,787,162 | 1,818,624 | 68,856 |
| AArch64 assembly | 6.066 | 5.706–7.545 | 1,730,300 | 1,687,552 | 33,512 |
| Tokio + Serde replay | 9.157 | 8.821–11.121 | 1,146,227 | 2,457,600 | 824,080 |

The AArch64 control processes trusted canonical input. It uses handwritten framing and copying. Clust uses optimized C library routines and supports a wider range of headers and validation cases. The prebuilt Rust replay includes the specialized reader, Tokio and Serde. Axum, Hyper and TCP remain unmeasured. These are local replay rates.

## Sustained replay and latency

The [longer experiment](../../../todo/sustained.py) reduces startup bias. It creates 16 tasks, reads and toggles them over 2,048 cycles and lists them every fourth cycle. Each process consumes 9,775,292 bytes and produces 17,550,070 bytes. The [15 timed rounds](sustained.json) followed one warm-up. Every response stream matched the model-checked digest.

| 98,832 requests | Median ms | Range ms |
| --- | ---: | ---: |
| Clust COLI | 41.989 | 35.472–55.311 |
| Clust PURO | 34.450 | 26.498–45.558 |
| AArch64 assembly | 39.557 | 30.148–54.938 |

PURO finished ahead of assembly in 14 of 15 pairs. The median of paired PURO/assembly ratios was 0.902. The workload differs from the main replay in both mix and size.

[One request at a time](latency.json) over pipes produced p50/p99 of 6.000/12.083 µs for PURO, 5.792/11.291 µs for COLI and 5.833/13.792 µs for assembly. This single run includes Python scheduling. The throughput gain did not translate to lower p50 or p99 versus COLI.

## Costs and checks

| Build metric | COLI | PURO | Change |
| --- | ---: | ---: | ---: |
| Clean ms | 654.101 | 668.869 | +2.3% |
| Edit ms | 652.196 | 667.453 | +2.3% |
| Clean peak RSS bytes | 62,341,120 | 63,488,000 | +1.8% |

Build times include Clust emission and Clang optimization and linking, with the C adapter precompiled. The edit rebuild changes the creation limit. Both ratios satisfy the +50% Clust ceiling. The Rust build comparison remains open.

The separate vector probe counted 39 allocation or resize calls, 535,024 requested bytes cumulatively, 271,616 live bytes at peak and zero outstanding at exit in each Clust mode. Compared with the scalar run, this removes five growth calls and adds 8,064 peak bytes. Assembly still has a smaller executable and a lower median peak RSS.

The driver tests malformed JSON, ambiguous framing, a full header, an oversized header, truncated data and all three delimiter split positions across the transport refill. CLI regressions check empty ranges, UTF-8 bytes, growth, invalid source and destination ranges, and loan restrictions. See [run instructions](../../../todo/README.md).
