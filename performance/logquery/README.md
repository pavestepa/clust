# LogQuery and PURO experiments

[LogQuery in Clust](main.cl) reads a byte stream, validates structured service logs, aggregates latency histograms and computes an alert fingerprint. The [Rust implementation](main.rs) takes slices directly from the input, searches with libc `memchr` and updates fixed counters in one pass. Clust code uses a fresh array per record, an ordinary search loop and a list of alerts per batch. Both implementations have a carry buffer for split records. A second build counts lines containing the exact byte string `ERROR`, a small subset of ripgrep.

The primary metric is elapsed time for one complete input including process startup and output. For indexed records and delayed fields the primary metric is live vector storage. Keep time and peak resident memory visible for both. See the [measurements and limitations](../results/2026-12-16/puro-regions/README.md).

## Run the application

From the repository root on a 64-bit Unix machine with Rust, Cargo and Clang installed, run the following commands.

```sh
cargo build --release --locked -p clust -p clust-runtime
CLUST_RUSTC=/missing CLUST_CARGO=/missing \
  target/release/clust build performance/logquery/main.cl --release --overflow-checks=on -o target/logquery-app
rustc --edition=2021 -C opt-level=3 -C overflow-checks=on performance/logquery/main.rs -o target/logquery-rust
printf 'api\t200\t49\t92\tok\nweb\t503\t1200\t67\tERROR\ninvalid\n' > target/events.tsv
target/logquery-app < target/events.tsv > target/clust.txt
target/logquery-rust < target/events.tsv > target/rust.txt
diff -u target/rust.txt target/clust.txt
```

Fields are separated by tabs. Each line contains a service (`api`, `web` or `job`), a three-digit HTTP status from 100 through 599, a decimal latency from 0 through 999999 ms, a decimal response size from 0 through 99999999 bytes and an opaque message. Numeric fields require ASCII digits. The message can be empty or include tabs, zero bytes and invalid UTF-8. LF ends a record. A final unterminated record counts. The 256 KiB read buffer bounds a single read. Memory for the longest split record can grow with the input.

The program prints 28 decimal counters, one per line.

| Lines | Meaning |
| --- | --- |
| 1 | Invalid records |
| 2–9, 10–17, 18–25 | One group each for api, web and job. Count, total response bytes, total latency, 5xx count and four latency bins covering 0–49, 50–199, 200–999 and 1000 ms or more |
| 26–28 | Alert count, total latency and bitwise XOR of latencies. A valid row is an alert when status is at least 500 or latency is at least 1000 ms |

The fixed-string variant prints a single count. Malformed records participate in this query. Multiple matches on one line count once.

## Reproduce the experiments

The harness needs Python 3.9 or later with assertions enabled, Git history containing `7307abd87e08857638e10fc6d1241793ffbb3c10`, tar, ripgrep, a writable project target directory and the two revisions' locked Cargo dependencies cached locally. Use the default Cargo target directory. The HTTP experiment also needs the cached Axum and Tokio dependencies.

```sh
CARGO_NET_OFFLINE=true cargo test --offline --locked --release -p clust-core --lib
CARGO_NET_OFFLINE=true cargo test --offline --locked --release -p clust --test commands puro_
python3 -B performance/logquery/measure.py
python3 -B performance/logquery/phases.py
CARGO_NET_OFFLINE=true python3 -B performance/todo/bench.py --axum --rust-replay --samples 10 --replay-samples 20
```

The optional [phase diagnostic](phases.py) runs after the main measurement. It repeats checked LLVM emission and optimization separately, checks each module against the original measured IR and saves compiler timers in `target/logquery/phases.json`. These timings diagnose the build budget. Use the complete build samples for the acceptance decision.

For a quick integrity check use `--records 1000 --builds 1 --runs 1`. The two numeric workloads keep their full sizes. The scripts replace generated files in `target/logquery` and `target/todo`. Preserve the two `samples.json` files after each run. To inspect plans, run the command below and compare with `CLUST_PURO=off`.

```sh
CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm \
  performance/logquery/main.cl --release --overflow-checks=on > target/logquery.ll
```

| Case | Program and checks | Independent control |
| --- | --- | --- |
| checked | Full log analytics with checked arithmetic | Rust slices and Python byte parser |
| analytics | Same application with wrapping arithmetic | Rust with matching flags and the same Python parser |
| search | Fixed-string line count with wrapping arithmetic | Rust, Python and `rg --no-config --color=never -a -F -c ERROR -` |
| signal | [Filtered sequence](signal.cl) of 8 million generated samples with two tuple projections, prefix queries and wrapping arithmetic | [Streaming Rust](signal.rs) and Python integers masked at the output |
| gather | [Indexed reads](gather.cl) of 1,048,576 pairs in a permuted order, 8 million lookups with checked arithmetic | [Rust scalar column](gather.rs) and Python evaluating the selected field from the index |
| retention | [Suspension](retention.cl) after copying a small field, with and without a later read of its source | Checked Clust with planning off, live-byte assertions and content checks |
| HTTP replay | [Todo](../todo/README.md) with HTTP framing, CRUD, JSON validation and serialization | State model, Rust replay, Axum over streams and an AArch64 control where available |

### Measurement protocol

- Compare planning off and optimized on the same compiler, the pinned earlier compiler with PURO enabled, and hand-written Rust. The pinned checkout is extracted with `git archive`. Rust and Clust are built in release mode. The script explicitly pairs overflow settings. Missing Rust tool paths inside Clust disable its bootstrap fallback. Check that analysis produces byte-identical LLVM to off, reject reported fallback, inspect plan markers and run separate optimized IR probes.
- The generator uses seed 14791 and inserts malformed records, blank bytes and an unterminated tail. Check each timed output against an independent Python implementation. Also run 14 edge corpora through each Clust and Rust log binary, including records spanning multiple reads, split matches and 2,000 randomized malformed inputs. The ripgrep comparison uses only the full nonempty corpus.
- Rotate process order after a warm-up. Measure the full build and link with an empty executable output, then change a threshold, literal or recurrence constant and rebuild with the old output in place. These are standalone compiler invocations with no incremental cache. Restore and rebuild the original sources before execution. Exclude compiler construction, dependency downloads, test generation and probes from elapsed time.
- Each raw sample is a pair of elapsed milliseconds and peak RSS bytes from `wait4` for the direct child. Build RSS may omit linker and compiler subprocesses. For execution this measures one binary. The [probe](probe.c) redirects Clust vector reallocations and releases in a separate executable. Its four values are successful requests, cumulative requested capacity in bytes, peak live requested bytes and final live bytes. These exclude allocator overhead, the probe header, unrelated runtime memory and transient copies during a realloc. A requested capacity is neither a count of physical allocations nor a measurement of bytes copied.
- The retention matrix covers three source lengths (4 KiB, 1 MiB and 16 MiB), two fields (20 and 1024 bytes), a yield or a one-millisecond sleep, two source lifetimes and both Clust modes. Snapshot immediately before and after the wait. The source and field coexist at the copy, so retiring the source can lower retention without affecting the peak.
- HTTP replay has its own [protocol](../todo/bench.py). Compare response status and decoded JSON across implementations. Require byte equality between Clust modes and the assembly control. Replay does not exercise a TCP listener, PostgreSQL, concurrency or queueing.

## Research basis

[Stream fusion](https://www.cs.tufts.edu/~nr/cs257/archive/duncan-coutts/stream-fusion.pdf) motivates eliminating intermediate collections using a producer and consumers. PURO recognizes recurrence relations in verified MIR, including a separate rule for delayed checked failure. [MLIR bufferization](https://mlir.llvm.org/docs/Bufferization/) motivates explicit checks for reads, writes and aliasing before changing storage. [LLVM coroutine lowering](https://llvm.org/docs/Coroutines.html) provides a reference for frame storage and lifetime. Clust uses its own continuation ABI and keeps its scheduler transitions. The [ripgrep searcher](https://docs.rs/grep-searcher/latest/grep_searcher/) has a much wider search contract. The comparison here covers only the fixed literal and line count on standard input.

See the [invariants](../../docs/architecture.md#verified-sequence-regions) and [repository checkpoints](../../docs/native-compiler-checkpoints.md#puro-research-and-implementation) for eligibility, remaining work and acceptance criteria.
