# Automatic Todo snapshot elision

1 January 2027 UTC · [Plan and status](../../../../docs/native-compiler-checkpoints.md#puro-model-default-31-december-2026)

**M14 removes the redundant copy without changing the original application
API, but this run did not establish a throughput gain.** Against the same
original Todo source on U13, paired throughput was −0.01%, with a 95%
interval from −0.53% to +0.46%. The candidate trailed the current
field-command source by 0.48% and the flat source by 3.29%. Keep U13 as
the default. M14 remains opt-in through `CLUST_PURO_MODELS=14`.

## Compiler rule

The [pass](../../../../compiler/src/puro/puro_snapshots.cl) analyzes physical
MIR after COLI. It recognizes complete byte-copy setters and direct scalar
setters, resolves mutable model parameters and follows a bounded straight
path from a loader call to a field overwrite. A loader variant can omit
a copy setter only when the field is not observed before the overwrite.
Other call sites retain the original loader. The specialized body keeps
address calculations, bounds and arithmetic checks, sibling fields, fault
edges and cleanup. Only the proven setter call becomes a unit result.

The proof admits concrete models with plain scalar and byte-array fields.
Constructors, custom or potentially observing cleanup, weak identity,
unknown callees, returned aliases, unresolved reborrow chains and branch
paths reject the candidate. Existing conflicting storage plans also reject
it. Bounds limit the search to 4096 candidate sites, 16 variants and 2048
cloned MIR blocks. The pass does not match Todo names, HTTP routes or a
particular field index. A two-buffer fixture omits field 2 while preserving
the other buffer and scalar flag; renamed declarations also qualify.

For Todo it selects one call in `TodoService.execute`: the rename arm's
`TodoStore.load` skips the old title snapshot, which `Todo.rename` would
immediately replace. The public repository and service signatures in the
original source remain unchanged. The current field-command application
is retained as a separate control.

## Four matched builds

All variants use one compiler revision, checked arithmetic and Clang `-O3`.
The runner verifies that its U13 output matches the frozen release CLI for
all three source profiles. It also verifies that M14 leaves the current
field-command and flat IR identical to U13, so those two controls reproduce
their existing pipeline.

| Variant | Source | Model level | Median requests/s |
| --- | --- | ---: | ---: |
| Baseline | Original full-update API | 13 | 2,712,108 |
| Automatic | The identical original source | 14 | 2,706,281 |
| Current | Field-specific repository commands | 14, identical IR to 13 | 2,726,234 |
| Flat | Flat router | 14, identical IR to 13 | 2,801,564 |

| Automatic throughput relative to | Paired difference | 95% interval |
| --- | ---: | ---: |
| Original API on U13 | −0.01% | −0.53% to +0.46% |
| Current field commands | −0.48% | −1.01% to −0.21% |
| Flat source | −3.29% | −3.56% to −3.00% |

In this fresh run the original API trailed flat by 3.38%, and the current
field commands trailed flat by 3.03%. Compare paired observations within
this run; do not subtract ratios from the earlier field-command study.
Ratios of the displayed medians can differ from medians of paired ratios.

## Untimed probes

The counter inserts events at the executed model setter memmove and memcmp
operations. It excludes transport and serializer copies. Each replay has
20,992 requests.

| Model setter metric | Baseline | Automatic | Current |
| --- | ---: | ---: | ---: |
| Copies | 28,672 | 24,576 | 24,576 |
| Copied bytes | 1,325,233 | 1,074,932 | 1,074,932 |
| Equality comparisons | 4,096 | 4,096 | 0 |

M14 removes 4096 copies and 250,301 bytes, or 14.3% of copy operations and
18.9% of copied bytes. It reaches the field-command copy volume. It still
checks the unchanged title when a flag update submits the full model to
`update`. Source address and bounds work also remains. The experiment
does not isolate the cost of those checks from code layout and inlining;
the byte reduction alone did not establish an execution-time improvement.

All three object builds record 33 vector allocation calls, 338,260
requested bytes, 173,312 peak live bytes and zero live bytes at exit.
Flat records 40 calls, 1,059,312 requested bytes and 533,760 peak live
bytes, also with zero live bytes at exit. These counters exclude transport,
the static slab and allocator overhead. Process peak RSS is separate in
the raw samples.

## Build costs

Twelve clean and twelve edited builds per variant, after a warm-up. The
edit changes the capacity guard from 4096 to 4095, starting from the same
original source and warmed outputs. Both kinds include LLVM emission,
Clang optimization and linking; the compiler rebuilds the whole module.

| Variant | Clean median, ms | Edited median, ms | Executable bytes |
| --- | ---: | ---: | ---: |
| Original API, U13 | 371.821 | 371.846 | 69,208 |
| Original API, M14 | 372.963 | 372.815 | 69,208 |
| Current field commands | 371.766 | 370.976 | 69,208 |
| Flat | 338.558 | 340.334 | 68,648 |

M14/U13 is 1.003 for both build kinds. M14/flat is 1.102 for clean builds
and 1.095 for edits. These pass the local 1.50 application budget. This
study contains no matched Rust build and does not close compiler C9.

## Verification

- The canonical responses match byte for byte across all four binaries,
  including the archived response digest. Invalid requests, delimiter
  splits, independent rows, tombstones and the capacity limit also pass.
- All four sanitized binaries pass the canonical 20,992-request replay
  and the independent 2144-request mutation oracle. Mutation responses
  match byte for byte too.
- The ordinary, renamed and inherited-base fixtures each pass debug,
  release and COLI-only execution under AddressSanitizer. Clang also links
  the undefined behavior sanitizer. The canonical C transport runs with
  both sanitizers. Clust functions carry AddressSanitizer annotations.
- The fixtures verify independent ownership, an observed snapshot, a
  retained copy, conditional replacement, custom cleanup, independent byte
  siblings, different field ordering, exact capacities, empty input and
  a 300-byte heap fallback.
- Three new compiler-mode regressions pass, including the same exit 101
  and diagnostic bytes on a loader bounds failure at U13 and M14.
  Off and analysis-only modes preserve their original IR at level 14.
- [Corpus verification](corpus.json) covers all 57 published examples and
  benchmark sources: 54 emit successfully and three retain their refusal.
  U13 results, including diagnostics, equal the frozen compiler. M14 changes
  none of their emitted IR; dedicated fixtures and Todo exercise the rule.

The full compiler-mode command passed 16 tests and failed
`published_programs_agree_on_llvm_and_unsupported_operations` on the existing
`examples/linked_tasks/main.cl` native/Rust PURO IR difference. The frozen
native CLI emits the exact same IR as the candidate for that case, so this
failure predates M14. [Verification record](verification.json) retains the
test name, command and native/reference digests. The suite is not reported
as fully passing.

## Protocol and reproduction

The primary hypothesis and rejection condition were recorded before timing:
elide the dead snapshot without an API change, and reject a throughput-gain
claim when the paired 95% interval includes 1.00. The claim is rejected here.
The copy-elision result is independently verified by the untimed probes.

The run used macOS 26.6.2 arm64, Apple Clang 21.0.0 and the release compiler
with bootstrap P8+P9. Layout-dependent bootstrap specializations retained
their review warning. `TODO_BATCH=1` selects the same 16 KiB buffered C
transport for every process. Timings include startup, input, handling and
output. They measure one stdio HTTP stream and do not establish TCP,
PostgreSQL, concurrent-service or cross-platform performance.

After all builds, probes and sanitizer work, one untimed rotation precedes
480 measured rounds. Order rotates and reverses every four rounds; each
variant occupies each position 120 times. No compiler build or verification
job runs during timing. Intervals use 5000 bootstrap resamples of paired
round ratios with a fixed seed. They do not correct for autocorrelation or
multiple comparisons. Individual times, RSS, source and binary hashes,
compiler source hashes and plan diagnostics are in [results.json](results.json).
[Source snapshots](sources/) and [fixtures](fixtures/) preserve the inputs.

Preserve the existing U13 release CLI before rebuilding the modified
compiler. From the repository root:

```sh
mkdir -p target/compiler-copy-elision
cp target/release/clust target/compiler-copy-elision/baseline-compiler
cargo build --offline --locked --release -p clust
python3 -B performance/todo/objects/snapshot_study.py \
  --baseline-compiler target/compiler-copy-elision/baseline-compiler \
  --rounds 480
```

The frozen compiler used in this run has SHA-256
`feb2aa70f6f1261efca08733a44c4f0d7b608a18119a1fd061eddc88b39d830a`;
the candidate has SHA-256
`772b8c6cace517b7d736c99ead5576260d01ea76be6039ffaead8053c844992a`.
Check current source and fixture hashes against the archive when replaying
a later revision. Generated binaries and LLVM IR stay under `target`.
Eliminating unchanged-field comparisons across repository calls and
demonstrating a useful speed gain remain open.
