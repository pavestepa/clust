# P11. Reuse verified MIR before PURO planning

17–18 December 2026 · macOS ARM64 · [restricted P9](../p9/README.md#restricting-the-rule-to-infrequent-calls) · [P10](../p10/README.md)

**PURO skipped a second lowering and reachability pass for 3,526 of the compiler's 3,902 functions (90.36%).** The planning loop rebuilt the 344 functions returning read-only views and the 32 returning mutable views. The compiler requested 650.44 MB less memory across 1,504,237 fewer allocations and resizes. All four variants emitted the same LLVM IR.

| Full compiler LLVM emission | P9 | P9 + P11 | P9 + P10 | P9 + P10 + P11 |
| --- | ---: | ---: | ---: | ---: |
| Graphs built again for planning | 3,902 | 376 | 3,902 | 376 |
| Allocation requests | 97,285,018 | 95,780,781 | 97,285,018 | 95,780,781 |
| Cumulative requested MB | 81,343.90 | 80,693.46 | 81,343.90 | 80,693.46 |
| Peak live MB | 1,326.34 | 1,326.34 | 1,044.93 | 975.02 |

P11 lowered the peak live payload by **6.69%** when added to P9 + P10. Adding P11 to P9 alone left the peak unchanged. The later emission phase was already using more memory than the planning phase in that variant. P10 and P11 together reduced peak live payload by **26.49%** against restricted P9.

These are requested payload bytes. The paired measurements below separately test peak process RSS and wall time. In the data files, `p9` is the restricted control, `p10` adds P10 to that control and `_reuse` adds P11 to either one. The new rule is a specialization in the experiment harness. The Rust host, Clust compiler sources and default compiler behavior remain unchanged.

## Where the savings occurred

A [separate probe](../../../../puro-compiler/p11/phases.c) instrumented the same 8,299 call sites as P9. It measured [five windows](phases.csv) on the full compiler. The unmodified P10 peak trace was reproduced exactly after excluding the additional window records.

| Stage | Requests before → after | Cumulative MB before → after | Peak live MB before → after |
| --- | ---: | ---: | ---: |
| Build planning inputs | 1,528,500 → 24,263 | 662.74 → 12.29 | 1,027.89 → 675.63 |
| Run planner | 7,673,326 → 7,673,326 | 2,990.97 → 2,990.97 | 1,044.93 → 692.67 |
| Release planning inputs | 0 → 0 | 0 → 0 | 1,027.96 → 675.70 |
| Lower ABI | 3,417,625 → 3,417,625 | 907.83 → 907.83 | 681.95 → 681.95 |
| Generate LLVM | 19,806,974 → 19,806,974 | 1,911.29 → 1,911.29 | 975.02 → 975.02 |

The constructor, lower and prune sites each ran 376 times instead of 3,902. **Requested bytes for preparing planning inputs fell 98.14%.** The exact difference of 650,444,901 bytes accounts for the complete reduction in allocation traffic, or 0.80% of requested bytes across the whole compiler. After release both runs held exactly 668,302,894 bytes. The unchanged later peak limits the overall gain.

The new [peak stack](peak-stack.csv) reached request 95,746,555 during `Module.flush_sites`, while interning a source file name. The [allocation origins](peak-owners.csv) sum to 975,018,170 bytes. Buffers originating in flow construction accounted for 356.05 MB. The largest single allocation was the **271.52 MB LLVM body buffer**, last resized by `m.body.append_string(b.out)`. The source name copy identifies the instant of peak occupancy. It accounts for only a small portion of the live data.

For P12, measure whether storing completed function bodies in segments can eliminate the growing intermediate body buffer without changing output order or retry behavior. The [snapshot](peak.json) also records 912.04 MB during body feedback and 910.38 MB during final byte conversion. If those stages remain unchanged, lowering the emission peak alone could reduce the overall peak by at most another 6.46% on this input.

## Paired measurements

| Full compiler | Median RSS, MiB | Paired RSS change | Median seconds | Paired time change |
| --- | ---: | ---: | ---: | ---: |
| P9 → P9 + P11 | 1,858.21 → 1,833.36 | -6.57% [-13.26, +0.61] | 19.657 → 19.568 | +0.10% [-0.90, +0.30] |
| P9 + P10 → P9 + P10 + P11 | 1,783.05 → 1,711.19 | -5.81% [-14.47, +1.83] | 19.524 → 19.424 | -0.34% [-1.24, +0.23] |
| P9 → P9 + P10 + P11 | 1,858.21 → 1,711.19 | -9.92% [-17.21, -2.30] | 19.657 → 19.424 | -0.89% [-1.61, -0.67] |

The first two rows isolate P11 against each parent. The third includes P10. The change is the median of per-round ratios, which can differ from the ratio of the two medians. Negative changes favor the candidate. Brackets give the paired interval.

### Smaller programs

Each column shows the incremental effect of P11 against the indicated parent.

| Project | RSS on P9 | Time on P9 | RSS on P9 + P10 | Time on P9 + P10 |
| --- | ---: | ---: | ---: | ---: |
| `branches/8` | +1.49% [+1.19, +2.09] | -3.60% [-8.71, +0.72] | +0.59% [+0.00, +1.79] | +1.93% [-1.05, +12.26] |
| `chain/256` | -0.36% [-0.54, -0.09] | +0.76% [-0.66, +1.62] | -1.21% [-1.62, -1.08] | -0.42% [-2.11, +2.04] |
| `compiler/cursor_test` | -2.54% [-3.00, -2.13] | -3.16% [-4.07, -2.73] | -14.57% [-14.86, -13.92] | -3.49% [-5.29, -2.92] |
| `database` | -2.13% [-2.20, -1.65] | -3.04% [-4.58, -1.41] | -13.21% [-13.59, -12.87] | -3.11% [-5.00, -2.83] |
| `generic/64` | -0.61% [-0.79, -0.36] | -2.56% [-3.74, -1.38] | -3.54% [-3.75, -3.26] | -2.17% [-3.02, +0.58] |
| `graph` | -0.77% [-1.66, -0.38] | -1.20% [-1.69, +0.05] | -6.23% [-6.36, -6.09] | -0.83% [-2.61, -0.17] |
| `invoice/clean` | -0.45% [-1.19, +0.00] | -0.45% [-3.47, +3.36] | +0.75% [+0.00, +1.20] | +1.11% [-4.61, +7.90] |
| `literal/4096` | -1.22% [-2.15, -1.00] | -1.49% [-6.03, +1.87] | -1.45% [-2.64, -0.72] | -0.07% [-0.93, +1.78] |
| `router/renamed` | -0.82% [-0.98, +0.00] | -2.04% [-2.26, -1.62] | -7.48% [-7.58, -7.04] | -1.89% [-4.39, -1.52] |
| `router/reordered` | -0.11% [-0.60, +0.38] | -1.77% [-2.46, -1.07] | -7.22% [-7.49, -6.66] | -2.41% [-2.98, -1.62] |
| `todo-http` | +0.45% [-0.06, +1.10] | -2.11% [-2.39, -1.17] | -7.48% [-7.74, -7.25] | -1.85% [-3.13, -1.62] |
| `todo-pg` | -0.22% [-0.49, +0.11] | -1.71% [-3.12, -0.68] | -7.46% [-8.10, -7.10] | -2.51% [-4.01, -1.56] |

**Full compiler.** Adding P11 lowered RSS in seven of ten pairs against either parent. Both incremental intervals include a possible regression. The comparison that includes P10 and P11 against restricted P9 shows an RSS reduction in eight pairs and a time reduction in nine. Its paired medians were **−9.92% RSS** and **−0.89% time**. The combined comparison cannot assign either improvement to P11 alone. RSS varied substantially, so all four arms use controls from the same rounds.

**Smaller programs.** Against P9 + P10, P11 lowered RSS in ten of twelve comparisons and elapsed time in seven. The compiler cursor test saw the largest incremental RSS improvement at 14.57%, with a 3.49% time reduction. Against P9 alone, RSS fell in six comparisons and rose in one, while seven time comparisons improved. Some small RSS changes occurred even in projects that never entered the mixed planning path, including a 1.49% increase on the branch example. Code placement and process variation can affect these results. The four no-view controls showed no change in requested bytes or peak live payload.

## Why the planning input can be borrowed

[Validation](../../../../../compiler/src/coli/validation.cl) constructs a fresh builder with result access zero for each function, lowers its converged body, checks structure, and prunes unreachable paths. Only an accepted result can reach emission. The structural check observes the graph and reports errors. Successful checking preserves the graph. Loan, write, suspension and ownership checks stay in place.

[Emission](../../../../../compiler/src/llvm/ir_emit.cl) derives the view flag from the function's verified return origins. [Preparation](../../../../../compiler/src/puro/puro.cl) already uses the verified array directly if no function returns a view. Otherwise it builds a new array for all functions. The only new input to each builder is the result access selected for that particular function. A view can change return lowering, the block structure, local slots and cleanup. Ordinary functions use the same zero access, function body, type registry and declarations as their accepted graph. The original lower and prune operations are deterministic on those inputs.

The [independent observer](../../../../puro-compiler/p11_scan.py) compared both arrays just before planning, including nested operands, vector capacities, cleanup lists, masks and spans. It ran on restricted P9 before applying P11. Across the [13 workloads](cases.csv), nine constructed planning arrays. All 4,141 ordinary functions in the 4,638 paired graphs matched. Every view differed. Four projects already used the verified array directly. The [raw observations](scan.json), [field counts](fields.csv) and [per-function comparisons](graphs.csv) provide a check against the static argument. These observations do not select functions in the compiler.

On the compiler input the planning set had 376 extra blocks and 376 extra locals. Among 316,220 corresponding block positions, 1,880 differed. The equal graphs alone accounted for 338,917,088 bytes of reserved block and local vector trees. The cost of the temporary array of graph descriptors remains.

### Scope and ownership

The [rewriter](../../../../puro-compiler/p11_build.py) accepts two exact LLVM modules and checks the planning loop, caller chain, vector push, drop glue, layouts and site map. The experiment retains the original no-view path. On the mixed path the new branch runs **before** the builder constructor.

1. The [guard](../../../../puro-compiler/p11/reuse.c) checks vector lengths, append position, return access, the original view flag, complete field ownership, entry block, empty work stacks and the destination ownership stamp. Any failed condition follows the original constructor, lowering and pruning path.
2. On success, the compiler copies one descriptor, clears its ten field ownership bits and uses the existing append and cleanup paths. The verified descriptor and every backing allocation retain their original ownership. Reallocation of the new outer array moves descriptors only.
3. Planning reads the borrowed graphs synchronously and records its choices in the module. The temporary array is destroyed before ABI lowering. Its drop glue frees the rebuilt view graphs and skips all borrowed fields. The verified owner stays alive through validation, emission and any retries.

This relies on the reviewed checked caller, unchanged lowering inputs and the planner's read-only use. A different module requires a fresh proof. A general optimizer would need to establish those facts from compiler data and prove the same lifetime and failure properties.

### Why the rule ends before ABI lowering

[Two functions](planning-only.csv) matched while planning and then changed during [physical lowering](../../../../../compiler/src/llvm/ir_abi.cl). Function 723 grew from 209 to 219 blocks and from 135 to 141 locals. Function 724 grew from 577 to 582 blocks and from 333 to 337 locals. These two counterexamples account for the difference between the 3,526 reusable planning graphs and the 3,524 physical matches in P10. Extending the same view test directly to ABI lowering would miss both rewrites. The P10 guard and all post-ABI verifiers remain active on the combined path.

## Controls and method

- The [guard test](../../../../puro-compiler/p11/test_reuse.c) checked the first and later slots, compared the entire fixture before and after the call and rejected 27 invalid admissions. It passed under AddressSanitizer and UndefinedBehaviorSanitizer as well as in an optimized build. The [allocation probe](allocations.json) records the exact sequence of reuse decisions. Both candidates agreed with every function in the independent scan. The P10 physical match counts also stayed unchanged.
- Both uninstrumented candidates matched [109 corpus results](checks.json), including 101 accepted inputs and eight expected refusals. Each matched the original outputs on the [37 allocation workloads](traffic.csv) with zero live tracked payload at exit. Nine emission tasks made fewer requests. Seven had a lower peak with P10 and none had a lower peak over P9 alone. Syntax and checking are outside the changed path.
- [Native checks](native.json) compiled and executed all twelve smaller projects for each candidate with Cargo and rustc unavailable. The Clust compiler emitted LLVM before each build. Todo and router objects used the existing deterministic C client. Status, stdout and stderr were checked against the pinned cases.
- The [fault harness](../../../../puro-compiler/p11_fault.py) exercised six paths on each of three programs with both P10 and P11. [Results](recovery.json) cover normal operation, forced ABI rejection, forced driver retry, a fault after the temporary array contains both ownership modes, refusal of all loans and refusal of the first loan. Both retries matched independent PURO-off output. Disabling reuse restored the exact P10 allocation counts and peak. The synthetic unwind produced no output and no live tracked payload. Only the diagnostic binary substitutes status 119 for the final C export abort. The four binaries also agreed on emitted bytes and explanation streams in off, analyze and optimize modes for five inputs.

The [build record](build.json) identifies the two controls and two candidates. The [measurement plan](plan.json) fixes peak RSS as the primary metric. For each of thirteen emission projects the runner first warmed up all four compilers, then ran ten measured rounds with paired order reversed in alternate rounds. Each comparison puts each member first five times. Each process runs with an empty tool search path, `CLUST_PURO=optimize`, `--release` and `--overflow-checks=on`. The timer covers process launch through exit after LLVM emission. It excludes downstream native compilation and output hashing. Diagnostic builds and allocation counters are separate from timing.

[Raw rounds](pairs/) include wall time, process peak RSS and user and system CPU time. The [summary](summary.csv) includes quartiles, paired ratios and sensitivity to omitting any two rounds. Intervals use the second and ninth ordered ratios in ten pairs with nominal 97.85% coverage under independent continuous observations. An interval crossing zero percent is inconclusive. The smaller project comparisons are exploratory, with no adjustment for multiple tests. No samples were removed. Payload uses decimal MB and RSS uses MiB.

## Reproduction

Run the guard test and verify stored observations from the repository root with Python 3.9 or later and assertions enabled. Verification regenerates the CSV summaries. No compiler build is needed for this check.

```sh
lab=performance/puro-compiler
tmp="$(mktemp -d)"
clang -std=c11 -O2 -Wall -Wextra -Werror "$lab/p11/test_reuse.c" -o "$tmp/guard" &&
"$tmp/guard" &&
python3 -B "$lab/p11_verify.py"
```

For a fresh experiment, first reproduce [P10](../p10/README.md#reproduction), including its P9 and P8 prerequisites. Keep those binaries, modules, results and environment variables in place. Both parent IR digests must match exactly. Use a fresh results directory and run serially on an idle machine. Scratch objects stay under `target/puro-compiler/p11`.

```sh
lab=performance/puro-compiler
export PURO_P11_DIR="$(mktemp -d "$PWD/target/puro-compiler/measure-p11.XXXXXXXX")"
python3 -B "$lab/p11_scan.py" &&
python3 -B "$lab/p11_build.py" &&
python3 -B "$lab/p11_measure.py" &&
python3 -B "$lab/p11_peak.py" &&
python3 -B "$lab/p11_fault.py" &&
python3 -B "$lab/p11_native.py" &&
python3 -B "$lab/p11_verify.py"
```
