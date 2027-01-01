# Eliminating unchanged title comparisons in Todo

1 January 2027 UTC · [Plan and status](../../../../docs/native-compiler-checkpoints.md#puro-model-default-31-december-2026)

**M15 removed all 4096 redundant title comparisons in the canonical replay
without changing the original Todo API.** Throughput rose by 0.50% over
M14 in the primary run and 0.63% in a second run with every launch order
represented equally. Neither run established a difference from the current
field-command API. The flat implementation remained faster.

## Throughput

Both runs use identical executables on macOS 26.6.2 arm64, Apple Clang
21.0.0 and the release compiler with bootstrap P8+P9. Layout-dependent
bootstrap optimizations retained their review warning. The three
application source profiles match the [previous study](../todo-snapshots/README.md)
byte for byte. Compare paired measurements within each run.

| Program | Level | Rotating order, requests/s | All orders, requests/s |
| --- | ---: | ---: | ---: |
| Original API | U13 | 2,371,207 | 2,412,354 |
| Original API | M14 | 2,381,316 | 2,419,844 |
| **Original API** | **M15** | **2,393,433** | **2,428,312** |
| Current field commands | M15 | 2,398,218 | 2,432,556 |
| Flat router | M15 | 2,452,408 | 2,498,527 |

Each cell below gives the median paired difference in throughput and its
95% bootstrap interval. A positive value favors the original API on M15.

| M15 relative to | Rotating order, 480 rounds | All orders, 480 rounds |
| --- | ---: | ---: |
| Original API on U13 | +0.93% [+0.53%, +1.23%] | +0.89% [+0.54%, +1.09%] |
| Original API on M14 | +0.50% [+0.21%, +0.88%] | +0.63% [+0.30%, +0.97%] |
| Current field commands | −0.14% [−0.56%, +0.18%] | −0.14% [−0.60%, +0.32%] |
| Flat router | −2.17% [−2.54%, −1.96%] | −2.68% [−3.06%, −2.37%] |

The paired gap to flat fell from 2.84% on M14 to 2.17% on M15 in the
first run and from 3.38% to 2.68% in the second. The second interval
extends beyond a 3% gap. These two samples support a modest improvement
over M14 for this replay. They do not prove equivalence with the current
API or a general speedup. M15 remains opt-in via `CLUST_PURO_MODELS=15`.
The native default stays U13.

## What changed at runtime

The probes instrument only the model setter's bulk moves and byte
comparisons. They run in separate executables outside timed rounds.
The flat router has no model setter.

| Program | Copies | Copied bytes | Comparisons | Comparisons on the mixed trace |
| --- | ---: | ---: | ---: | ---: |
| Original API on U13 | 28,672 | 1,325,233 | 4,096 | 968 |
| Original API on M14 | 24,576 | 1,074,932 | 4,096 | 968 |
| Original API on M15 | 24,576 | 1,074,932 | 0 | 259 |
| Current field commands | 24,576 | 1,074,932 | 0 | 259 |

The first three measurements use the canonical 20,992-request stream.
M14 already removed 18.9% of copied bytes relative to U13. M15 keeps
that volume and eliminates the comparison on each flag update. The
2,144-request mixed trace includes 709 flag updates, exactly the drop
from 968 to 259 comparisons. A separate four-request probe changes
`"one"` to `"two"` between two flag updates. M14 makes three comparisons.
M15 and the current application each make one and preserve the new title.
The general setter still contains `memcmp` for unproven updates.

All four object builds record 33 vector allocations, 338,260 requested
bytes, 173,312 peak live bytes and zero live bytes at exit. Flat records
40 allocations, 1,059,312 requested bytes and 533,760 peak live bytes,
also with zero live bytes at exit. These counters exclude the transport,
static slab and allocator overhead.

## Build costs

Medians cover 15 clean builds and 15 edits per variant after warm-up.
Both include LLVM emission, optimization and linking. The edit changes
the capacity limit from 4096 to 4095 and rebuilds the module.

| Program | Clean, ms | Edited, ms | Executable bytes |
| --- | ---: | ---: | ---: |
| Original API on U13 | 458.216 | 450.955 | 69,208 |
| Original API on M14 | 470.097 | 473.384 | 69,208 |
| Original API on M15 | 495.842 | 466.277 | 69,208 |
| Current field commands | 481.574 | 477.668 | 69,208 |
| Flat router | 460.259 | 411.928 | 68,648 |

M15/M14 was 1.055 for clean builds and 0.985 for edits. M15/flat was
1.077 and 1.132 respectively. These median ratios fit the local 1.50
budget. The samples vary considerably. This study includes no matched
Rust build and does not close C9.

## How M15 proves equality

The [original API](sources/old-api/domain.cl) loads an independent snapshot,
calls a scalar setter for the flag and passes the whole model to
[`update`](sources/old-api/repository.cl). The [M14 pass](../todo-snapshots/README.md)
already removes the overwritten title copy on rename. M15 targets the
other path, where `load` copied the bytes from the row that `update` will
write back to.

The [new analysis](../../../../compiler/src/puro/puro_roundtrip.cl) runs on
physical MIR after COLI. It recognizes two concrete parameters, an indexed
read or write through a vector field and one complete byte setter. The
direction of the copy reverses between the two methods. Both must use the
same store, model, vector field, scalar key, constant subtraction and byte
field. Direct indexing without a subtraction also qualifies. The compiler
checks the incoming edges of the path between the calls. A join could
otherwise reach the update without executing the load.

A proven scalar setter may change a sibling field other than the key.
Projected stores, other calls, branches, ambiguous aliases, nontrivial
cleanup and incompatible storage plans prevent selection. The pass shares
the M14 limits of 4096 candidate sites, 16 variants and 2048 cloned MIR
blocks. Each access method has at most 128 blocks and the search between
calls stops after 48 steps.

Only the proven call uses a private update variant. It keeps both row
lookups, checked index arithmetic, bounds checks, sibling writes and the
fault paths. Equal bytes imply equal lengths, but `copy()` exposes exact
capacity. The [emitter](../../../../compiler/src/llvm/ir_emit.cl) skips the
setter only for a positive capacity equal to the stored length. Empty
arrays, scoped storage and arrays with spare capacity follow the normal
setter. The response and stored title retain separate ownership. Other
calls, including rename, keep the ordinary update body.

## Correctness checks

- The runner checks U13 and M14 against the pre-change release CLI on
  all three application sources. On the current and flat sources, M15
  emits the same LLVM IR as U13. All three original-API measurements use
  byte-identical input sources at the same path.
- The [published corpus](corpus.json) covers 57 examples and benchmark
  inputs. U13 and M14 match the frozen compiler byte for byte, including
  diagnostics. M15 changes none of the 54 successful emissions or the
  three refusals.
- The [writeback fixture](fixtures/puro_roundtrip.cl) selects two calls
  sharing one private body. It exercises independent storage, spare
  capacity, empty input, 300-byte payloads and a different field order.
  Ten other paths preserve ordinary writeback, including a changed key,
  collection, offset, model or store, mutation of either byte source,
  an intervening helper and a join reached without loading.
- Checked subtraction underflow and an out-of-bounds lookup retain
  exit code 101 and identical diagnostics across U13, M14 and M15.
  Analysis-only and disabled planning retain the original IR.
- All five fixtures, including renamed copies and the inherited-base
  case, pass debug, release and COLI-only execution with AddressSanitizer.
  All five applications pass both HTTP traces with instrumented Clust
  functions and the C transport built with AddressSanitizer and the
  undefined behavior sanitizer. The runner also checks invalid requests,
  split delimiters, tombstones, row isolation and capacity exhaustion.

The [compiler-mode run](verification.json) passed 18 of 19 tests. Both
new tests passed. The existing
`published_programs_agree_on_llvm_and_unsupported_operations` failure
compares `examples/linked_tasks/main.cl` with the Rust reference using
`CLUST_SEMANTIC=off` for the native side. That native IR matches the
frozen M14 compiler exactly and differs from the Rust output.

## Measurement protocol

The primary comparison is original-API M15 against original-API M14.
A speed gain requires the lower bound of the paired 95% interval to exceed
1.00. The other comparisons are descriptive. All five programs use the
same release compiler, checked arithmetic, Clang `-O3` and the buffered
16 KiB C transport with `TODO_BATCH=1`. Each process handles the same
20,992-request HTTP stream over stdio. Elapsed time includes process
startup, input, request handling and output. These measurements do not
cover sockets, PostgreSQL, concurrent clients or other platforms.

All builds, checks, sanitizer runs and probes finish before the measured
replay. A warm-up precedes the first 480 rounds. The starting program rotates and
the order reverses every five rounds. Each program occupies each position
96 times. The point estimate is the median of within-round throughput
ratios. It can differ from the ratio of the two displayed medians. The
interval uses [5000 bootstrap resamples](../../../universality/report.py)
of those pairs with seed 14791. It does not adjust for serial correlation
or multiple comparisons.

After the primary run, a [second replay](../../../todo/objects/confirm_writeback.py)
checked sensitivity to the launch order. It verifies the original input
and binary hashes, warms up each program, then runs four shuffled cycles
of all 120 permutations using seed 1501. Every response must match the
primary digest. The [confirmation data](confirmation.json) uses the same
paired estimator. The two runs are reported separately.

[Primary data](results.json) includes individual durations, process peak RSS,
build samples, probe counts, compiler decisions and digests. The
[source snapshots](sources/) and [fixtures](fixtures/) preserve the inputs.
Binaries and intermediate LLVM files stay under `target`.

## Reproduction

Save the M14 release CLI before rebuilding the compiler with M15. The
frozen binary used here has SHA-256
`772b8c6cace517b7d736c99ead5576260d01ea76be6039ffaead8053c844992a`.
The [runner](../../../todo/objects/snapshot_study.py) compares both U13
and M14 with that executable on identical source paths. Start at the
repository root with this binary saved at the path below.

```sh
cargo build --offline --locked --release -p clust
cargo test --offline --locked --release -p clust --test compiler_modes
python3 -B performance/todo/objects/snapshot_study.py --models 15 \
  --baseline-compiler target/compiler-roundtrip/m14-compiler \
  --rounds 480 --build-rounds 15
python3 -B performance/todo/objects/confirm_writeback.py
```
