# P9. Shorter ownership lifetimes in the Clust compiler

17 December 2026 · macOS ARM64 · [frozen compiler](../../../../puro-compiler/checkpoints/c8/build.json) · [P8 rounded control](../p8/README.md#follow-up-on-physical-allocation-sizes)

**Keep the restricted rule as a research candidate.** On the full compiler project it reduced peak live payload by **15.95%** and peak process RSS by **6.03%**. The median paired time change was **−0.38%**. The broader rule saved a similar amount of RSS but cost **5.90%** more time. Neither rule was enabled in the production compiler.

| Full compiler LLVM emission | Broad rule | Restricted rule |
| --- | ---: | ---: |
| Functions changed out of 2,123 | 51 | 3 |
| Peak tracked payload, MB | 1,577.97 → 1,326.01 | 1,577.97 → 1,326.34 |
| Median peak RSS, MiB | 2,293.17 → 2,148.37 | 2,296.01 → 2,160.98 |
| Median elapsed time, seconds | 19.696 → 20.746 | 19.558 → 19.450 |
| Pairs with lower RSS | 10 of 10 | 10 of 10 |
| Pairs with lower elapsed time | 0 of 10 | 8 of 10 |

The observed benefit comes from releasing large groups of data after their last verified use. The full run still issued 97,285,018 allocator requests. Each compiler produced the same 195,556,369-byte LLVM module. Both comparisons use new runs of the rounded P8 compiler on the same sources. The Rust production compiler remains the reference for correctness. This study makes no new timing comparison against Rust.

**Small inputs limit the recommendation.** The restricted rule raised peak RSS on eight of ten smaller workloads by 0.50% to 2.02% in paired measurements. The largest increase in process medians was 0.77 MiB on `compiler/cursor_test/check`. RSS fell 1.94% on `todo-pg/emit-llvm`. Elapsed time regressed 0.89% on `database/check` and was inconclusive on the other nine. Retain the rounded P8 comparison for further work and test the restricted rule on independent projects before considering a default.

**Sensitivity to unusual peaks.** The restricted [full-project pairs](cold/pairs/compiler-full-emit-llvm.json) include 2,011.94 MiB for P9 in pair six and 2,462.53 MiB for P8 in pair eight. The main result includes both. Omitting both leaves a 5.85% reduction. Across all 45 ways to omit two pairs, the reduction ranges from 5.85% to 6.22%. The high P8 observation resembles the earlier P8 outlier. The live payload counters do not identify its cause.

## Restricting the rule to infrequent calls

The broad rule raised elapsed time on seven of the ten smaller workloads and on the full compiler. The [follow-up](../../../../puro-compiler/p9_cold.py) uses a static estimate of invocation frequency. Starting at the single exported entry, it follows a callee only if there is exactly one incoming direct call in the P7 map, the caller has already qualified and the call block is outside every control-flow cycle. This is a profitability filter. Safety still comes from the original per-function plan.

The [filter](cold/build.json) reached 40 functions. Three had plans, covering 43 cleanup entries in `clustFrontend`, `resolve_project` and the polymorphism preparation pass. For this ablation the script substitutes only complete verified function bodies into the rounded P8 IR. It checks every replaced body against P9, every remaining body against P8 and the module envelope against both. It produces a separate uninstrumented binary and an allocation probe. No planner decisions are recombined within a function.

The [109 corpus observations](cold/checks.json) still match. The [37 counter comparisons](cold/traffic.csv) show identical peaks for the two P9 variants in 32 cases. The largest difference is 332,416 bytes on the full compiler. The restricted peak of 1,326,343,678 bytes preserves 99.87% of the broad rule's reduction. Each request count and total requested payload still match P8. Detailed allocation-site snapshots below compare P8 with the broad version only.

The restricted comparison has its own [plan](cold/plan.json) and [raw pairs](cold/pairs/). It was designed after observing the initial slowdown. Its evidence is exploratory because it reuses the same projects. Timing differences can include code placement, allocator behavior and the cost of running cleanup at different points. The experiment does not isolate a single cause of the slowdown.

## Why the peak moved in the broad experiment

The P8 run reached its first maximum on request 97,285,018, the final one. The module body, the finished string and the byte array used for writing overlapped with earlier stages. The three largest individual buffers occupied **818,540,559 bytes** together. They held 271,519,432, 351,464,758 and 195,556,369 bytes respectively. Another 359,600,702 bytes originated in validation. The full breakdown is in the [P8 owner table](round-owners.csv).

| Full project, peak live payload in decimal MB | P8 rounded | P9 shorter lifetimes |
| --- | ---: | ---: |
| Body feedback | 912.38 | 912.04 |
| Validation | 870.42 | 805.81 |
| LLVM emission inside `checked.emit` | 1,390.99 | **1,326.01** |
| Finish the output string | 1,382.45 | 714.86 |
| Convert the finished string to bytes | **1,577.97** | 910.38 |

Early cleanup removes 602,949,312 live bytes between returning from `checked.emit` and entering `output.finish` on this path. This includes the verified graph and input data needed until the compiler no longer has to retry emission. Earlier cleanup before validation contributes further savings. Peak payload at the final conversion falls by **667.59 MB**. The whole-program peak falls by **251.96 MB** because the earlier emission phase becomes the limiting point. See the [P8 phase trace](round-phases.csv) and [P9 phase trace](regions-phases.csv).

The P9 peak is request 97,250,792 during `flush_sites` in [IR emission](../../../../../compiler/src/llvm/ir_emit.cl). The triggering name copy is small. Summing only first-allocation rows from [flow.cl](../../../../../compiler/src/mir/flow.cl) in the [P9 owner table](regions-owners.csv) gives **699.05 MB**, or 52.72% of peak payload. Of this, 349.08 MB started before the active emission call and 349.97 MB started inside it. Block arrays alone account for 265.66 MB, split into two equal halves. The module body still occupies 271.52 MB.

This pattern matches the coexistence of the checked graph and the graph built by [ABI lowering](../../../../../compiler/src/llvm/ir_abi.cl). The counters identify allocation sites and overlapping lifetimes. They cannot establish that the graph contents are identical or can be safely shared. The next layout study should measure which columns change and which remain immutable, including on the retry path. Dropping the checked graph unconditionally would remove the fallback input.

## What this says about regions and arenas

Shortening the lifetime of an owning root releases a group of buffers through its existing cleanup. This changes their overlap while keeping the allocation strategy fixed. Across [37 counter runs per compiler](traffic.csv), every check and emission workload had a smaller peak and all twelve syntax workloads were unchanged. Each case kept the same allocator request count and cumulative payload. For the full compiler these were **97,285,018 requests** and **81,343,904,986 bytes**. Every case matched its expected output and ended with zero live payload.

A single monotonic arena per driver stage would be a poor starting policy here. During body feedback alone, 23,224,706 blocks were both born and freed within that call. Their final sizes sum to **41.04 GB**. With the same allocation stream, retaining every such block until return without reusing any freed space would require at least that much payload capacity even ignoring earlier resize versions and escaping blocks. The actual tracked peak during that call is about 912 MB. This lower bound applies only to that hypothetical allocation policy. We did not measure an arena allocator's RSS. A smaller arena with a reset inside the loop or a recycling allocator would have different behavior.

At the new peak, blocks of at most 256 bytes contain 66.03 MB, about 5% of tracked payload. Packing them might still affect allocator overhead. The largest measured opportunity for reducing simultaneous payload is the graph storage.

## Paired observations

Each comparison used its own fresh P8 rounded control. Changes show the median paired ratio minus one with its interval. Negative values favor P9. The [broad](summary.csv) and [restricted](cold/summary.csv) tables also report the medians, quartiles and number of pairs favoring P9.

| Workload | Broad RSS | Broad time | Restricted RSS | Restricted time |
| --- | ---: | ---: | ---: | ---: |
| `compiler/full/emit-llvm` | -6.30% [-6.47, -6.15] | +5.90% [+4.66, +6.36] | -6.03% [-6.37, -5.81] | -0.38% [-0.69, -0.06] |
| `todo-pg/check` | +0.07% [-0.63, +0.28] | +6.43% [+6.12, +7.19] | +0.94% [+0.21, +1.46] | -0.75% [-1.24, +0.14] |
| `todo-http/check` | -0.49% [-1.44, +0.41] | +4.75% [+4.16, +5.51] | +0.28% [+0.00, +0.57] | -0.24% [-2.42, +0.27] |
| `compiler/cursor_test/check` | +1.25% [+1.08, +2.09] | +2.42% [+0.98, +5.05] | +2.02% [+1.73, +2.18] | -0.02% [-0.49, +0.61] |
| `database/check` | -1.14% [-1.28, -0.74] | +0.34% [-0.34, +0.93] | +0.50% [+0.37, +1.29] | +0.89% [+0.15, +1.08] |
| `graph/check` | +0.16% [-0.47, +0.63] | +0.35% [-2.09, +1.37] | +1.90% [+1.11, +2.38] | +0.75% [-2.05, +2.02] |
| `router/renamed/check` | -0.14% [-0.83, +0.35] | +6.92% [+5.46, +7.18] | +0.83% [+0.48, +1.47] | +0.09% [-0.39, +0.31] |
| `router/reordered/check` | -0.07% [-0.69, +0.21] | +6.87% [+6.34, +7.52] | +1.08% [+0.21, +1.52] | -0.41% [-5.50, +2.58] |
| `todo-pg/emit-llvm` | -2.30% [-3.02, -1.79] | +5.17% [+4.03, +6.96] | -1.94% [-2.52, -1.24] | -0.88% [-4.87, +1.49] |
| `todo-http/emit-llvm` | -1.04% [-1.56, -0.33] | +4.16% [+3.61, +4.55] | +0.68% [+0.39, +0.91] | -0.32% [-1.03, +0.49] |
| `todo-pg/syntax` | -0.82% [-1.02, -0.41] | -1.99% [-10.35, +6.39] | +1.02% [+0.82, +1.43] | +2.45% [-1.78, +9.16] |

## How the experiment works

### Locating simultaneous lifetimes

The [profiler](../../../../puro-compiler/p9_profile.py) matches all 8,299 [P7 call sites](../p7/sites.csv) by function, MIR block and target on each module. It also labels P8's guarded initial reservation at site 543. A separate [counter](../../../../puro-compiler/p9/peak.c) intercepts only the LLVM module's explicit reallocations and frees. A resize counts its entire new size. Payload includes unused reserved capacity. Headers, the POSIX adapter, stacks, allocator metadata and rounding inside the system allocator are excluded.

The independent allocation probe supplies the high-water mark. On the first request reaching it, the counter saves the call stack and the request number. On the next resize or free of each old block it recovers that block's size at the snapshot. A resize creates a new version, so later resizes and a repeated peak cannot count the same bytes twice. Each run must reconstruct the peak exactly, match request count, cumulative bytes and output hash, and finish at zero live bytes. The counter test also checks repeated peaks, cross-phase resizes and corrupt records.

- [P8 snapshots](round-snapshots.json) and [P9 snapshots](regions-snapshots.json) preserve the raw reports. Record `T` has requests, requested bytes, peak, final bytes, maximum simultaneous blocks and recovered bytes. Record `K` has first peak request, blocks at peak, active driver site, allocation site and active calls. The [P8](round-peaks.csv) and [P9](regions-peaks.csv) tables cover all 37 workloads.
- [P8 owners](round-owners.csv) and [P9 owners](regions-owners.csv) describe the full project. `O` groups blocks by first allocation, `L` by most recent request and `D` by the innermost driver call at first allocation. Each view sums to the same peak. The [P8](round-origins.csv) and [P9](regions-origins.csv) file totals group the first view by source file. Attribution stays with storage after a move. An origin site identifies where storage was obtained, even if another local now owns it.
- After site, block count, bytes and largest block, the remaining columns are overlapping byte counts. `escaped` means the frame around the original non-core request has returned. `small` covers blocks up to 256 bytes. `earlier` counts origins outside the active driver invocation. `end_same_phase` counts versions retired while that invocation is still innermost. `immediately_retired` counts versions retired before any further successful allocation. The latter can include the entire final teardown.
- [P8 phases](round-phases.csv) and [P9 phases](regions-phases.csv) join the full project's driver sites. Each allocating site ran once on this path. Record `P` contains site, invocation, request counters at entry and exit, entry bytes, largest live payload observed at entry or on a request directly attributed to that phase, and exit bytes. A nested driver call has its own observations. Record `B` contains site, fresh blocks, blocks freed in the same innermost invocation and their summed last sizes. The last column measures traffic through short-lived storage, not simultaneous usage.

### Static rule and limitations

The [build script](../../../../puro-compiler/p9_build.py) patches a disposable copy of the Rust host with the P8 changes and a [region planner](../../../../puro-compiler/p9/regions.rs). The planner uses verified post-ABI MIR. It has no project names, site IDs, profile input or trained parameters. All P8 plans and the physical reservation rounding stay in place. The candidate runs the same Clust sources as the control.

1. Restrict the search to synchronous functions with at most 4,096 blocks and locals, at least 12 distinct non-core direct callees and a later call with at least 32 blocks before the original cleanup on some normal path. These thresholds bound search and estimate opportunity. They provide no safety evidence.
2. Consider single-definition, borrowed, locally owned class or vector roots with native cleanup stamps. Traverse aggregate and vector element types to reject custom destructors and unsupported representations. The pinned core's string and vector descriptors have built-in LLVM cleanup. Skip functions with weak targets, suspension, competing P8 plans, packed layouts, partial move maps or unfinished construction tracking.
3. Compute backward reachability from reads and writes over all successors. Walk forward from successful initialization to existing normal `EndStorage` edges. Add a root only after every possible future access, including those on fallback and panic paths. Bound both the eligible root count and chosen boundary count at 64 per function.
4. Independently traverse the continuation of each proposed release, reject a later use or destination, add the releases to a clone and rerun initialization and loan checks. Any failure discards that function's entire plan. Lower accepted releases through existing cleanup groups. The runtime stamp guards an uninitialized or moved root and is cleared before destruction. Original lexical and unwind cleanups remain in the program.

This is a research rule for the frozen synchronous compiler with its known core and synchronous POSIX adapter. The experiment assumes foreign callees respect the lifetime of passed buffers. It establishes no general rule for arbitrary unsafe pointer escapes, shared state, asynchronous cancellation or allocator failures. No arena allocator or new runtime service was installed. The planner lives only in the experimental host that builds the tested compiler. The measured compiler emits ordinary reference IR. Bootstrapping the planner itself and measuring the added planning cost remain separate work.

### Validation and measurement

The [build record](build.json) compares 2,123 function bodies and the surrounding module. All differences are confined to the 51 functions named by the plans. There are 245 additional cleanup entries for 155 distinct roots across alternative paths. The input IR grew from 195,562,799 to 195,726,721 bytes. Executable size went from 4,422,392 to 4,405,880 bytes.

The [corpus check](checks.json) matches exit status and both output hashes on 101 accepted inputs and eight expected refusals. The [26 controls](controls.json) cover both overflow modes. They include later reads, writes, replacement, loops, fallback, early return, user-defined element destruction and panic before or after release. A scalar copy allows cleanup before the next stage and reduces peak payload from 3,072 to 2,048 bytes. A live borrow of an object inside the vector causes the loan checker to reject the plan. The user destructor test retains all 128 calls. All runs finish with zero tracked live bytes.

The [measurement plan](plan.json) fixes peak process RSS as primary. Each of 11 workloads has one warm-up pair and ten measured pairs alternating order. Runs use macOS ARM64, `CLUST_PURO=optimize`, `--release --overflow-checks=on` and an empty tool search path. Each syntax sample averages three fresh processes. Other samples use one. The [observations](pairs/) cover launch through `wait4` without profiler calls or allocation counters. Exit status, output and diagnostics are checked after timing. This measures compilation through LLVM emission, excluding object generation, linking and building the experimental host.

The [summary](summary.csv) includes process medians, quartiles and paired ratios. The interval uses the second and ninth sorted ratios in ten pairs, with 97.85% nominal coverage for independent continuous observations. An interval spanning one is inconclusive. The intervals are per comparison with no correction for multiple tests. A median of paired ratios can differ from a ratio of medians. MB and GB are decimal. RSS uses MiB.

## Reproduction

Run from the repository root with Python 3.9 or later and assertions enabled. To verify the saved observations and regenerate the CSV tables, run the following commands. The first command requires Clang.

```sh
lab=performance/puro-compiler
python3 -B "$lab/p9_counter_test.py" &&
python3 -B "$lab/p9_verify.py" &&
python3 -B "$lab/p9_cold.py" --offline
```

For a fresh experiment, follow the [P8 reproduction steps](../p8/README.md#reproduction) through `p8_round.py` on the pinned toolchain. Retain the same bootstrap and P8 output directories, including their environment variables. Leave the machine idle during measurement. Scratch objects stay under `target/puro-compiler/p9`.

```sh
lab=performance/puro-compiler
export PURO_P9_DIR="$(mktemp -d "$PWD/target/puro-compiler/measure-p9.XXXXXXXX")"
python3 -B "$lab/p9_peaks.py" round &&
python3 -B "$lab/p9_build.py" &&
python3 -B "$lab/p9_controls.py" &&
python3 -B "$lab/p9_measure.py" &&
python3 -B "$lab/p9_verify.py" &&
python3 -B "$lab/p9_cold.py"
```
