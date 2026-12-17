# P10. Sharing identical MIR graphs during compiler emission

17 December 2026 · macOS ARM64 · [P8 rounded control](../p8/README.md#follow-up-on-physical-allocation-sizes) · [P9 restricted lifetime rule](../p9/README.md#restricting-the-rule-to-infrequent-calls)

**The full compiler rebuilt 3,902 graphs. Of these, 3,524 matched their verified counterparts (90.31%).** A guarded experiment kept the original backing storage for equal graphs. With P9 already shortening lifetimes, adding P10 reduced the peak live payload from **1,326.34 to 1,044.93 MB (−21.22%)**. Adding P10 directly to P8 left the 1,577.97 MB peak unchanged. That peak occurs later, when the finished output string is copied into bytes.

**Keep this as an experiment.** On the full project, P10 alone did not establish a reduction in peak process RSS or elapsed time against either parent. The combined P9 and P10 comparison against P8 measured **−6.41% RSS** and **−33.78% peak live payload**. That comparison includes P9's own benefit. There is no separate speedup claim and no new comparison with Rust.

All builds use the frozen Clust compiler sources. P10 changes the generated compiler's memory representation in a lab-only LLVM pass with an exact value guard. It runs after graph construction and preserves validation and fallback. The production compiler has no new rule enabled.

## Full compiler LLVM emission

| Full compiler | Median RSS, MiB | Paired RSS change | Median seconds | Paired time change |
| --- | ---: | ---: | ---: | ---: |
| P8 → P8 + P10 | 2,012.17 → 2,002.70 | +0.84% [-3.32, +5.19] | 19.616 → 19.601 | +0.17% [-0.64, +1.27] |
| P9 → P9 + P10 | 1,774.48 → 1,799.64 | -2.61% [-7.37, +12.63] | 19.573 → 19.470 | -0.40% [-1.05, +0.61] |
| P8 → P9 + P10 | 2,012.17 → 1,799.64 | -6.41% [-13.36, -1.57] | 19.616 → 19.470 | -0.47% [-1.27, +0.67] |

The first two rows isolate P10 against each parent. The third measures the combined effect of P9 and P10. Percentages use median paired ratios, so they can differ from a ratio of process medians. Negative changes favor the candidate. Brackets give the paired interval.

## Smaller emission workloads

| Project | RSS on P8 | Time on P8 | RSS on P9 | Time on P9 |
| --- | ---: | ---: | ---: | ---: |
| `branches/8` | -0.75% [-1.49, +0.00] | -3.58% [-9.07, +0.23] | +0.89% [+0.00, +1.19] | -1.20% [-8.59, +8.57] |
| `chain/256` | +0.63% [+0.27, +1.00] | -0.44% [-1.18, +0.57] | +0.36% [+0.18, +0.36] | -0.81% [-1.99, +1.17] |
| `compiler/cursor_test` | +0.43% [+0.12, +0.78] | -0.59% [-1.53, +0.23] | -5.31% [-5.52, -4.89] | +0.50% [-2.44, +1.78] |
| `database` | -1.64% [-1.96, -1.23] | -0.59% [-0.89, -0.37] | -1.86% [-2.14, -1.59] | +0.58% [-0.38, +1.70] |
| `generic/64` | -0.12% [-0.24, +0.06] | +0.39% [-1.57, +1.53] | -3.07% [-3.16, -2.97] | +0.77% [-0.47, +2.34] |
| `graph` | +0.58% [+0.39, +0.90] | +0.98% [-0.75, +2.04] | -1.53% [-2.17, -0.90] | +0.19% [-0.99, +1.02] |
| `invoice/clean` | -0.15% [-0.61, +0.61] | -1.38% [-4.95, +3.66] | +0.15% [-0.59, +0.30] | -0.84% [-6.03, +2.82] |
| `literal/4096` | +4.55% [+2.91, +6.08] | -0.76% [-2.02, +1.21] | +0.07% [-0.57, +1.86] | -2.47% [-4.30, -0.82] |
| `router/renamed` | -2.67% [-3.18, -2.38] | +0.08% [-0.51, +0.89] | -3.75% [-4.23, -3.08] | +0.42% [+0.06, +1.06] |
| `router/reordered` | -2.60% [-2.96, -2.53] | -0.11% [-1.42, +0.82] | -3.49% [-4.08, -3.23] | -0.14% [-0.82, +1.39] |
| `todo-http` | -1.16% [-1.49, -0.91] | +0.33% [-0.97, +1.12] | -3.13% [-3.41, -2.40] | +0.59% [+0.19, +1.14] |
| `todo-pg` | -2.70% [-3.01, -2.22] | +0.23% [-1.29, +1.70] | -3.43% [-3.72, -3.19] | -0.29% [-1.44, +0.36] |

For the P10 increment over P9, RSS fell in five rounds and rose in five. The interval includes both an improvement and a regression. The P9 RSS median was lower in this session than in the original P9 experiment. RSS varied substantially during these runs, so the comparisons only use contemporary controls. No outliers were removed. All builds emitted identical LLVM IR.

On the twelve smaller workloads, adding P10 to P9 lowered RSS in eight comparisons, raised it in one and left three inconclusive. Time increased 0.42% on the renamed router and 0.59% on Todo HTTP. Adding P10 to P8 alone raised RSS on four smaller workloads. The largest observed rise was 4.55% on the large literal, where the guard never ran. Binary layout and measurement variation can affect these comparisons even on paths with no sharing.

## Why the peak moved

The [paired request trace](curve.json) compares restricted P9 with P9 plus P10 on the compiler input. The [counter](../../../../puro-compiler/p10/curve.c) verified all 97,285,018 requests in order, matching the old and new sizes of each allocation or resize. The post-request live payload was smaller in 23,224,460 consecutive samples from request 74,053,491 through 97,277,950 inclusive, and equal everywhere else. This check compares payload at request boundaries. It does not measure page residency or time spent at each level.

| Request | Event | P9 live bytes | P9 + P10 live bytes | Saved bytes |
| ---: | --- | ---: | ---: | ---: |
| 73,897,678 | New peak, before the first saving | 1,044,928,856 | 1,044,928,856 | 0 |
| 75,684,890 | First maximum gap | 1,028,469,088 | 677,143,580 | 351,325,508 |
| 97,250,792 | Previous peak | 1,326,343,678 | 975,018,170 | 351,325,508 |

The [independent peak snapshot](peak.json) reached the same maximum at the same request. The [call stack](peak-stack.csv) ends in `Graph.bounded` during region selection. The `counts.push(n)` site last resized one 524,288-byte buffer. The [allocation origins](peak-owners.csv) account for all 1,044,928,856 bytes. Of these, **699,070,224 bytes** originated in `flow.cl`. Of that amount, 349,083,912 bytes were allocated before the emission phase and 349,986,312 bytes during it. The origin tracks the first allocation even when the buffer later grows elsewhere.

[PURO preparation](../../../../../compiler/src/puro/puro.cl) rebuilds the full set of graphs for planning when any function returns a view. The verified set remains live. This occurs before [ABI lowering](../../../../../compiler/src/llvm/ir_emit.cl) and the P10 guard. The planning graphs and the physical graphs are separate sets with different lifetimes. The measured 90.31% match rate applies only to the physical set. More sharing at the current insertion point cannot lower this earlier peak. P11 should first compare the planning graphs against the verified graphs, including return access and reachability, before testing whether repeated lowering can be skipped.

## How much of the second graph changed?

[ABI lowering](../../../../../compiler/src/llvm/ir_abi.cl) plans the whole set of signatures. When any graph needs a physical rewrite, it rebuilds a graph for every function, applies the transformations, then checks the result. The original verified graphs must remain available for validation and retries. The [observer](../../../../puro-compiler/p10/scan.c) reads the two sets just before [LLVM generation](../../../../../compiler/src/llvm/ir_emit.cl) without changing the compiler source.

On the full compiler input, **3,524 of 3,902 function graphs matched in every compared field**. The remaining 378 differed in both their block and local arrays. Across 13 emission workloads, nine constructed a separate physical set. Four went straight to generation with the verified set. Across the nine pairs of sets, 4,139 of 4,638 functions matched. These totals count individual functions, so the largest project dominates them.

| Compared field on the compiler input | Changed | Compared |
| --- | ---: | ---: |
| Result access mode | 376 | 3,902 |
| Entry block, result type, parameter list | 1 each | 3,902 |
| Owners and field tables | 378 each | 3,902 |
| Parent and construction tables, graph layout | 0 each | 3,902 |
| Any block field | 1,890 | 316,220 |
| End-of-storage list | 1,506 | 316,220 |
| Block target | 1,418 | 316,220 |
| Block kind | 1,134 | 316,220 |
| Normal and alternate successors | 756 and 382 | 316,220 |
| Arguments and operation | 384 each | 316,220 |

The physical graphs had 391 additional blocks and 386 additional locals. The [field counts](fields.csv) compare corresponding positions in the common prefix, including recursively paired nodes. Additional rows count separately. A difference at one position can reflect an insertion. Field differences overlap. The 1,890 changed pairs do not describe an edit distance. The guard works on whole graphs only.

[Cases](cases.csv) report which paths materialized a second graph. [Per-function rows](graphs.csv) show graph IDs, comparisons, lengths and physical vector payload. [Raw observations](scan.json) include the module hash for each workload. These are measurements of the unmodified rounded P8 program with a separate read-only observer.

## Physical layout

| Live vector family at the boundary, both sets combined | Initialized MB | Reserved MB | Unused MB |
| --- | ---: | ---: | ---: |
| Blocks | 182.26 | 265.66 | 83.40 |
| Locals | 56.41 | 80.35 | 23.94 |
| Arguments | 67.87 | 221.93 | 154.06 |
| Child nodes | 28.52 | 91.86 | 63.34 |
| Cleanup indices | 19.90 | 28.94 | 9.03 |

The [layout census](vectors.csv) measures initialized length and capacity times the compiled element size. A node is 144 bytes and a block is 288 bytes on this ABI. The checked vectors reserved 351.56 MB and the physical vectors 352.47 MB including outer graph arrays and ancillary tables. The combined 704.02 MB at this boundary differs from the 699.05 MB in [P9](../p9/README.md) because P9 grouped allocations by original source file at a different instant in a different build. String payloads, allocator overhead and resident pages are outside this census.

The equal graphs account for **338,014,272 bytes** of physical block and local vector trees, including nested arguments, children and cleanup lists. This is 98.03% of the 344,810,656 bytes in those trees. A smaller peak is possible only if those bytes overlap the limiting phase. The measured peak reduction can be smaller than the released storage.

There is also a separate capacity opportunity. The physical argument vectors reserved 111.08 MB for 33.96 MB of initialized elements. Of 190,913 nonempty argument arrays, 157,689 held a single node. A smaller initial allocation might trade memory for extra growth calls. That change was excluded from this experiment to preserve capacity observations and the allocator request stream.

## Tested representation and safety boundary

This is a post-ABI specialization for two pinned compiler modules. The Clust port, Rust compiler, runtime and standard library remain unchanged. The [rewriter](../../../../puro-compiler/p10_share.py) checks whole-module hashes, the post-ABI call-site map, LLVM type declarations, the relevant function bodies and the existing destruction mask. An unrecognized input stops the lab build. Applying this beyond the reviewed modules would require a general ownership proof in the planner.

1. Append the freshly built physical graph normally. The successful push transfers ownership. A failed push follows the original failure edge without invoking the new guard.
2. Compare the new element with the corresponding verified graph. The [guard](../../../../puro-compiler/p10/share.c) checks scalar fields, access modes, source spans, 128-bit constants, indices, tags, names, string contents, cleanup masks, vector lengths, capacities and initialized elements. It skips uninitialized capacity and padding. String backing addresses and ownership tags are irrelevant to read-only text. Nonempty work stacks, partial graph ownership or a traversal beyond the depth limit retain the physical owner. No digest substitutes for equality.
3. For an exact match, retire the freshly built graph using its existing LLVM drop glue. Substitute a shallow descriptor of the checked graph and clear the descriptor's ten ownership bits. The two outer arrays keep distinct storage. Only the original checked owner can destroy the borrowed fields. The physical array can still move or grow because its elements contain descriptors pointing into stable checked storage.
4. The remainder of the reviewed path only reads graph data. Checks for suspension, calls, moves, initialization and cleanup still run. The verified set remains alive through physical validation, generation and retries. The descriptors cannot escape this synchronous path. A changed graph retains all its own data. No source-specific edits bypassed lowering or validation.

The generated compiler links the comparison guard, so timing includes its cost. Sharing happens **after** building each physical graph. Both candidates still made 97,285,018 allocator requests for 81,343,904,986 cumulative bytes on the full input. Long-term savings would require proving a graph unaffected before reconstructing it. This experiment provides an estimate of potential reuse and a reference check for such a proof.

## Correctness and recovery

- Both instrumented allocation runs matched their controls' exit status, output hash, request count and requested bytes for all 37 workloads. All finished at zero tracked live bytes. The guard matched the independent observer's admission count in every case. The [traffic table](traffic.csv) shows seven lower peaks for each comparison. The other thirty peaks stayed unchanged. Syntax and checking never entered the guard.
- Both uninstrumented candidates matched the [109 corpus observations](checks.json), including 101 accepted inputs and eight expected refusals. Each measured process also matched the frozen output hash and produced no diagnostics. All four arms emitted the same 195,556,369-byte LLVM module for the compiler input.
- The [guard test](../../../../puro-compiler/p10/test_share.c) accepts equal graphs with different storage and rejects 48 deliberate mismatches or invalid boundaries. The [recovery runs](recovery.json) exercise three inputs with four paths each. In addition to normal execution, a diagnostic build forces rejection after physical construction, forces the driver to retry after generation, or sets the fault flag after the first borrowed graph is installed.
- Both retries used the actual existing recovery bodies. Both emitted the exact bytes of a fresh P8 run with PURO disabled. The injected unwind reached the exported C boundary with no output and no live tracked payload. The [diagnostic build](../../../../puro-compiler/p10_fault.py) replaces only the final export abort with status 119 to make the counters observable. Internal aborts remain fatal. Fault injection is confined to the P8-based experimental variant.

## Measurement method

The [plan](plan.json) fixes peak process RSS as the primary metric. The [build record](build.json) identifies the two control binaries, two candidates and the guard. All runs used macOS ARM64, `CLUST_PURO=optimize`, `--release --overflow-checks=on` and an empty tool search path. All four processes ran once for warm-up and then in ten measured rounds per emission workload. Five permutations and their reversals balance which member of each pair ran first. Each observation uses a fresh process. Times run through LLVM output and exclude building or linking the resulting program.

The [raw observations](pairs/) contain wall time, process peak RSS and user and system CPU time. The compiler's stdout and stderr were checked after the clock stopped. The allocation probe, census, admission counters and forced failures run separately. The [summary](summary.csv) gives medians, quartiles and paired ratios. The interval spans the second and ninth ordered ratios in ten rounds, with nominal coverage of 97.85% under independent continuous observations. An interval covering one is inconclusive. The comparisons have no multiple-testing correction. Sensitivity columns give the minimum and maximum paired median across the 45 ways to leave out two observations. Bytes use decimal MB or GB and RSS uses MiB.

## Reproduction

From the repository root, run the structural guard test and verify the saved observations with Python 3.9 or later and assertions enabled. Verification regenerates the CSV tables without timing any compilers.

```sh
lab=performance/puro-compiler
tmp="$(mktemp -d)"
clang -std=c11 -O2 -Wall -Wextra -Werror "$lab/p10/test_share.c" -o "$tmp/guard" &&
"$tmp/guard" &&
python3 -B "$lab/p10_verify.py"
```

For fresh timings, first reproduce [P9 through the restricted variant](../p9/README.md#reproduction) on the pinned toolchain. Retain the same bootstrap path, P8 and P9 outputs and their environment variables. This lab requires the exact two input IR hashes in the build record. The request-by-request check temporarily needs 2.34 GB for its reference trace and removes it on exit. Scratch modules and objects stay under `target/puro-compiler/p10`. Run serially on an idle machine.

```sh
lab=performance/puro-compiler
export PURO_P10_DIR="$(mktemp -d "$PWD/target/puro-compiler/measure-p10.XXXXXXXX")"
python3 -B "$lab/p10_build.py" &&
python3 -B "$lab/p10_scan.py" &&
python3 -B "$lab/p10_share.py" &&
python3 -B "$lab/p10_fault.py" &&
python3 -B "$lab/p10_measure.py" &&
python3 -B "$lab/p10_curve.py" &&
python3 -B "$lab/p10_peak.py" &&
python3 -B "$lab/p10_verify.py"
```
