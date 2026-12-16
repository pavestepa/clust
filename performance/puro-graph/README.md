# PURO field paths and storage experiments

The [results](../results/2026-12-16/puro-graph/README.md) compare the checked native compiler with `94fe487` and handwritten Rust. The [checkpoint](../../docs/native-compiler-checkpoints.md#further-puro-work) tracks remaining work.

## Reproduce

Run from the repository root with Git history, Python 3, Cargo, Rust, Clang and its AddressSanitizer runtime available. Use a quiet machine for timing. The driver writes to `target/puro-graph/`.

```sh
python3 -B performance/puro-graph/bench.py
python3 -B performance/puro-graph/report.py
```

The driver builds the baseline from a Git archive in a temporary directory. To reuse an existing release binary from that exact revision, add `--baseline path/to/clust`. The current runtime is shared. Each report includes compiler and runtime SHA-256 hashes. The driver uses the [study utilities](../puro-study/study.py) for sampling, linking, input, and instrumentation. The historical patch is never applied. In the validation files, `stock` means the previous compiler, `off` means that compiler with PURO disabled, and `prototype` means the current release compiler. The CLI regression tests compare the current compiler with its own `off` mode.

Run an individual stage using `--only graphs`, `--only validate` `--only time` or `--only tuned`. Use `--builds` and `--runs` to change the primary measured rounds. The separate [gather control](gather.rs) crosses the initial capacity and index operation in Rust over 48 execution rounds. The report checks compiler hashes across all four files and validates the timing source hashes. To inspect the recorded results, run the following command using the matching source tree.

```sh
python3 -B performance/puro-graph/report.py performance/results/2026-12-16/puro-graph
```

## Workloads

| Case | Logical workload | Rust control |
| --- | --- | --- |
| [Graph](graph.cl) | Construct 262,147 vertices with eight fields and two successors, replace one vertex, then follow 1,048,576 edges. Read the cost through a returned loan and choose a successor in a helper. | [Dense vertex](graph.rs) with three fields and exact capacity. `--cfg full` retains all eight. |
| [Lookup](../puro-study/lookup.cl) | Read two nonadjacent fields in 2,097,152 random accesses to 524,288 rows. | [Tuned lookup](../puro-study/reference.rs) packs two fields, preallocates and uses a bit mask. The full row control grows normally. |
| [Growth](growth.cl) | Append 300,001 generated integers and sum a permutation. | [Exact capacity](growth.rs) or ordinary growth with `--cfg grow`. |
| [Gather](../logquery/gather.cl) | Generate one million pairs and read the second column eight million times. | [One scalar column](../logquery/gather.rs) with ordinary growth. |
| [Fold](../puro-study/fold.cl) | Sum a field from four-element rows through two forwarding functions. | [Handwritten streaming sum](../puro-study/reference.rs) or materialized rows. |

Each native build uses release optimization and checked arithmetic. Rust uses one code generation unit. The driver disables the Rust fallback for Clust, rotates execution order and discards a warm-up round in each phase. Timings include process startup. Program RSS is the process high-water mark. The [allocation probe](../logquery/probe.c) separately measures logical live bytes requested for Clust vector storage. Neither the probe nor AddressSanitizer is linked into a timed program.

## Correctness

The graph stage replaces the successor calculations with reads from standard input. It exercises self-links, a ring, shared successors, disconnected components and 32 generated edge sets. A Python walk supplies the expected result after rewiring. The [weak backedge](../../examples/clust_weak_backedge/main.cl) additionally checks the return code, parent and child destruction order, and expiration of the weak handle.

The validation stage covers all 15 nonempty projections of two nested four-field types. It runs the current compiler's compact cases under AddressSanitizer and verifies that the generated IR has sanitizer checks. It also checks the graph and gather kernels in both overflow modes, 27 suspended-request cases, and LLVM output or diagnostics for 68 historical programs. See the [native regression tests](../../cli/tests/commands/puro_regions.rs) for additional failures, identity, aliasing and ABI checks.
