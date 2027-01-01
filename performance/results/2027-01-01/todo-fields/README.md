# Todo repository field commands

1 January 2027 UTC · [Current plan](../../../../docs/native-compiler-checkpoints.md#puro-model-default-31-december-2026)

**Field-specific commands reduced the fresh gap to the flat Todo source
from 3.55% to 2.63%.** The candidate gained 1.03% paired throughput over
the full-update repository API, with a 95% bootstrap interval of +0.18%
to +1.66%. The candidate gap interval is 2.23% to 3.36%; the 1–3% target
is not established across that interval. These are buffered, single-stream
HTTP replays on Darwin arm64. They do not measure live TCP or PostgreSQL.

## Change

Previously, `TodoService` loaded a complete response snapshot, changed one
field, then submitted the whole snapshot to `update`. A rename copied the
old title before replacing it. A flag update resubmitted the unchanged
title, triggering the M2 equality check. The new repository commands
prepare the response and publish only the requested field:

- `rename` snapshots the new title and stored flag, then updates the stored title.
- `set_done` snapshots the stored title and requested flag, then updates the stored flag.

The caller still owns an independent response snapshot. Stored titles do
not alias request buffers or retained response snapshots. The collection,
service, controller and serializer remain separate layers. The point
adapter implements the same commands and keeps its native row under the
existing host lock. No compiler transformation or model default changed.

## Paired replay

| Source | Median requests/s | Paired throughput relative to flat | 95% interval |
| --- | ---: | ---: | ---: |
| Full-update baseline | 2,784,446 | −3.55% | −4.12% to −2.98% |
| Field commands | 2,803,723 | −2.63% | −3.36% to −2.23% |
| Flat | 2,882,469 | — | — |

The primary comparison is field commands against the full-update baseline:
**+1.03%**, interval **+0.18% to +1.66%**. Paired ratios are calculated
within a round; they need not equal ratios of the displayed medians.
The historical 3.86% gap used an earlier run. The fresh baseline above is
the appropriate control for this source change.

## Untimed copy and allocation probes

The copy probe counts executed memmove operations and byte counts in the
model setter fast paths, and their M2 memcmp calls. It does not count all
transport, serializer or vector copies.

| Model setter metric per 20,992-request replay | Baseline | Field commands |
| --- | ---: | ---: |
| Copies | 28,672 | 24,576 |
| Copied bytes | 1,325,233 | 1,074,932 |
| Equality comparisons | 4,096 | 0 |

The candidate removes 4,096 copies and 250,301 copied bytes: 14.3% fewer
copies and 18.9% fewer bytes. The remaining title copy on a flag update
creates the independent response snapshot. Heap probes for both object
variants record 33 vector allocation calls, 338,260 requested bytes,
173,312 peak live bytes and zero live bytes at exit. The flat control
records 40 calls, 1,059,312 requested bytes and 533,760 peak live bytes.
These payload counters exclude transport storage, the static slab and
allocator overhead; process RSS samples are recorded separately.

## Build costs

Each value is the median of nine builds through linking, after a warm-up.
The local edit changes the capacity guard from 4096 to 4095 and starts
from the same original source and warmed outputs. The compiler emits the
whole module for both kinds of build.

| Source | Clean build, ms | Edited build, ms | Executable bytes |
| --- | ---: | ---: | ---: |
| Full-update baseline | 368.223 | 367.148 | 69,208 |
| Field commands | 366.014 | 370.445 | 69,208 |
| Flat | 335.882 | 335.041 | 68,648 |

The candidate-to-baseline ratios are 0.994 for clean builds and 1.009 for
edited builds. Both also stay below the 1.50 ceiling against the flat
control. No matched Rust application build was measured in this study.

## Correctness

All three binaries matched all 20,992 oracle responses and the same full
response digest. The runner also checked invalid requests, delimiter
boundaries, missing and deleted IDs, row isolation and the 4096-item limit.
The [ownership fixture](../../../todo/objects/field_updates.cl) checks
independent request and snapshot storage, repeated flags, equal titles,
shrinking and growing titles, preservation of the other field, deletion
with retained snapshots, and rejected updates. It passed debug and release
execution with U13 and COLI-only, plus a separate instrumented build.

AddressSanitizer instruments emitted Clust code. AddressSanitizer and the
undefined behavior sanitizer instrument the C transport. All three
sanitized binaries passed the canonical replay and the same 2,144-request
mutation oracle, including repeated identical patches and tombstones.
The mutation responses also matched byte for byte between variants.
The current application passed native and Rust-reference semantic checks.
The staged P0 point adapter passed native checking, LLVM emission and
Clang object compilation; its live network behavior was not remeasured.

## Protocol and reproduction

The hypothesis and rejection condition were recorded before timing:
field commands reduce overwritten snapshots and unchanged-title checks;
reject a throughput claim if the paired 95% interval includes 1.00.
The runner builds all three sources with one release compiler, U13,
checked overflow and Clang `-O3`. Runtime environment uses `TODO_BATCH=1`:
the common C transport buffers input and output in 16 KiB blocks. Each
measurement includes process startup, input, handling and output.

One warm-up precedes 240 measured rounds. Order rotates and reverses every
three rounds; each variant occupies each position 80 times. Timing follows
all compilation, instrumentation and correctness work. Intervals resample
paired round ratios 5,000 times with a fixed seed. They describe this host
and corpus and do not account for autocorrelation or other distributions.

The run used macOS 26.6.2 arm64 and Apple Clang 21.0.0. The release CLI
reported bootstrap P8+P9. Its SHA-256 is
`feb2aa70f6f1261efca08733a44c4f0d7b608a18119a1fd061eddc88b39d830a`.
[Raw results](results.json) contain compiler and source hashes, toolchain
version, input and response digests, individual timings, build samples,
RSS and probes. [Source snapshots](sources/) preserve all three inputs.

From the repository root, with the matching release CLI built:

```sh
python3 -B performance/todo/objects/field_study.py \
  --baseline performance/results/2027-01-01/todo-fields/sources/baseline \
  --out target/todo-field-updates/replay
```

The candidate comes from the current `performance/todo/objects` modules;
check their hashes against the archived `sources/fields` snapshot before
comparing a later revision. Generated executables and LLVM IR stay under
`target`. The historical model and socket runners retain their original
source controls and are separate experiments. General compiler removal of
cross-call copies, larger live sets and slab sizing remain open.
