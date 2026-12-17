# P13. Selecting combinations of PURO rules

18 December 2026 · macOS ARM64 · [P8](../p8/README.md) · [P9](../p9/README.md) · [P10](../p10/README.md) · [P11](../p11/README.md)

**Tracking the peak at each compiler stage was sufficient when all three rules fit. Searching combinations helped when only two fit.** With a two-rule limit, the [Clust selector](../../../../puro-compiler/p13/search.cl) found the lowest measured peak live payload for all 13 inputs. Adding the best rule at each step found it for seven. The largest difference was 13.22% on `database`.

The primary experiment allowed three rules. Both the bounded search and the greedy search using stage peaks reached the minimum for all 13 inputs. The full compiler selected the same three rules as P11 and reproduced its **975.02 MB** peak. P13 adds a way to choose the rules. The production compiler and the Clust port are unchanged.

## When composition matters

Counts show inputs that reached the smallest measured peak among all legal subsets. Each rule costs one unit. The number of allowed rules and the number of plans examined are separate limits.

| Maximum rules | Greedy using one peak | Greedy using stage peaks | Greedy using measured neighbors | Bounded search, up to 6 plans | Exhaustive stage model |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 13/13 | 13/13 | 13/13 | 13/13 | 13/13 |
| 2 | 6/13 | 7/13 | 7/13 | 13/13 | 13/13 |
| 3 (primary) | 6/13 | 13/13 | 13/13 | 13/13 | 13/13 |

On `database`, P9 was the best first step. It reduced the peak from 12.58 to 11.91 MB. Keeping P9 left room for P10, which moved the peak to planning at 11.55 MB. Starting over with P10 and P11 instead lowered the peaks during emission and planning together. Finishing the output then determined the maximum of 10.02 MB. Even giving the greedy algorithm exact measurements for every next step left it stuck with P9.

| Input with two rules | Greedy P9 + P10, bytes | Selected P10 + P11, bytes | Peak reduction |
| --- | ---: | ---: | ---: |
| database | 11,550,748 | 10,023,504 | 13.22% |
| compiler/cursor_test | 30,429,985 | 27,711,582 | 8.93% |
| graph | 4,042,087 | 3,872,770 | 4.19% |
| router/renamed | 12,538,776 | 12,297,299 | 1.93% |
| router/reordered | 12,541,537 | 12,299,879 | 1.93% |
| todo-pg | 12,538,688 | 12,297,162 | 1.93% |

In all six rows, each algorithm evaluated six distinct plans. The greedy search scored the baseline, all three single rules and the two pairs containing P9. The bounded search could spend a visit on the pair without P9. Counting evaluations excludes the cost of computing bounds. The other seven inputs had identical choices under these two policies. The router variants and Todo workloads share code. Treat the [39 decisions](selection.csv) as repeated tests on 13 inputs, several of them related.

## Why the full compiler needs stage peaks

All variants start from rounded P8. P9 limits early release to the previously reviewed sites. P10 shares a physical graph after an exact match. P11 borrows a verified input graph where planning would reconstruct it unchanged. The table shows measured high-water marks of tracked payload in decimal MB. Bold values determine the overall peak.

| Additional rules | Front end | Planning | ABI | Emission | Finish |
| --- | ---: | ---: | ---: | ---: | ---: |
| None | 912.38 | 1,109.57 | 1,097.92 | 1,390.99 | **1,577.97** |
| P9 | 912.04 | 1,044.93 | 1,033.28 | **1,326.34** | 910.38 |
| P10 | 912.38 | 1,109.57 | 746.59 | 1,039.66 | **1,577.97** |
| P11 | 912.38 | 757.31 | 1,097.92 | 1,390.99 | **1,577.97** |
| P9 + P10 | 912.04 | **1,044.93** | 681.95 | 975.02 | 910.38 |
| P9 + P11 | 912.04 | 692.67 | 1,033.28 | **1,326.34** | 910.38 |
| P10 + P11 | 912.38 | 757.31 | 746.59 | 1,039.66 | **1,577.97** |
| P9 + P10 + P11 | 912.04 | 692.67 | 681.95 | **975.02** | 910.38 |

P10 and P11 each leave the finish peak untouched. Looking only at each rule's overall peak therefore selects P9 and stops. A stage-aware policy sees emission become limiting after P9, planning after P10 and emission again after P11. The selected peak is **26.49% below P9** and **38.21% below P8**. Those savings belong to the existing rules. The [complete profiles](profiles.csv) include predictions, requests, bytes and the dominant stage for every combination.

## Time and process memory

| Full compiler | Median RSS, MiB | Paired RSS change | Median elapsed, s | Paired time change |
| --- | ---: | ---: | ---: | ---: |
| P8 → P9 | 2,294.06 → 2,153.12 | -5.99% [-14.48, -5.79] | 19.687 → 19.545 | -0.31% [-1.30, +0.84] |
| P8 → P9 + P10 + P11 | 2,294.06 → 1,824.49 | -20.49% [-20.85, -20.22] | 19.687 → 19.410 | -1.01% [-2.02, -0.63] |
| P9 → P9 + P10 + P11 | 2,153.12 → 1,824.49 | -15.52% [-15.60, -7.13] | 19.545 → 19.410 | -1.23% [-2.02, +0.48] |

The triple had lower peak RSS and elapsed time than rounded P8 in all ten pairs. Against the scalar policy's P9 choice, peak RSS fell in nine pairs and elapsed time in seven. The time interval against P9 includes zero. Use within-session comparisons because RSS varied between the P10, P11 and P13 sessions. The full compiler table compares the resulting binaries. It does not measure a speedup over the identical P11 triple.

### Three rules allowed, compared with rounded P8

| Input | Selected | Live peak change | Paired RSS change | Paired time change |
| --- | --- | ---: | ---: | ---: |
| branches/8 | P9 | -12.00% | +0.75% [+0.30, +0.90] | -0.35% [-8.41, +3.12] |
| chain/256 | P9 | -25.09% | -0.09% [-0.36, +0.18] | -0.26% [-1.12, +1.03] |
| compiler/cursor_test | P9 + P10 + P11 | -30.75% | -16.97% [-17.51, -16.55] | -3.12% [-3.90, -0.68] |
| database | P9 + P10 + P11 | -24.95% | -15.36% [-15.90, -14.58] | -1.99% [-3.53, -0.57] |
| generic/64 | P9 | -0.16% | -0.63% [-0.73, -0.36] | -0.39% [-1.64, +1.14] |
| graph | P9 + P10 + P11 | -20.60% | -6.89% [-7.20, -6.45] | -1.43% [-2.39, +0.40] |
| invoice/clean | P9 | -20.84% | +1.83% [+1.21, +2.44] | -0.86% [-2.97, +2.18] |
| literal/4096 | P9 | -0.38% | +2.95% [+1.75, +3.72] | +0.21% [-1.41, +2.39] |
| router/renamed | P9 + P10 + P11 | -14.76% | -12.09% [-12.23, -11.56] | -1.70% [-2.34, -1.64] |
| router/reordered | P9 + P10 + P11 | -14.76% | -12.24% [-12.57, -12.10] | -2.50% [-2.78, -2.03] |
| todo-http | P9 | -5.98% | +0.29% [+0.13, +0.52] | -0.64% [-1.05, +0.32] |
| todo-pg | P9 + P10 + P11 | -14.76% | -11.75% [-12.09, -11.60] | -1.75% [-2.18, -1.71] |

Including the full compiler, six inputs improved on both secondary metrics. RSS improved on eight, rose on four and was inconclusive on one. Time improved on six and was inconclusive on seven. All four RSS regressions occurred where P9 alone minimized the tracked peak with the fewest rules. The largest median increase was 0.31 MiB on `literal/4096`. On `todo-http`, P9 and P9 + P10 tied on tracked peak, yet choosing the simpler P9 increased paired RSS by 3.02% relative to the scalar choice of P9 + P10. This is a concrete limitation of the objective.

### Two rules allowed, compared with the greedy pair

| Input | Selected | Live peak change | Paired RSS change | Paired time change |
| --- | --- | ---: | ---: | ---: |
| compiler/cursor_test | P10 + P11 | -8.93% | -11.36% [-11.70, -11.07] | -3.24% [-5.11, -2.01] |
| database | P10 + P11 | -13.22% | -10.89% [-11.15, -10.68] | -2.32% [-3.35, -1.24] |
| graph | P10 + P11 | -4.19% | -4.28% [-4.39, -3.90] | -1.15% [-1.56, -0.56] |
| router/renamed | P10 + P11 | -1.93% | -5.34% [-5.74, -4.93] | -2.13% [-2.34, -1.78] |
| router/reordered | P10 + P11 | -1.93% | -5.12% [-5.26, -4.88] | -1.66% [-4.99, -1.12] |
| todo-pg | P10 + P11 | -1.93% | -5.18% [-5.39, -4.72] | -1.83% [-3.82, -0.28] |

These six are the only inputs where the bounded and stage-aware greedy policies disagreed at this budget. Each comparison favors P10 + P11 over P9 + P10 on both secondary metrics. These are exploratory comparisons on the same inputs used to measure single-rule effects.

The [runner](../../../../puro-compiler/p13_measure.py) warmed each executable once, then collected ten [paired rounds](pairs/). Reversing the order of consecutive rounds put each member of each pair first five times. Each process ran `emit-llvm` with `CLUST_PURO=optimize`, `--release`, `--overflow-checks=on` and an empty tool search path. The timer covered process launch through exit. Output hashing, profiling, selection, building the compiler variants and downstream native compilation are outside that interval. The 12 smaller inputs ran all eight variants. The full compiler ran P8 plus the distinct policies selected at the primary budget. Other full-compiler combinations have payload measurements only in this run.

Each reported change is the median of ten paired ratios, expressed relative to the control. Brackets give the second and ninth ordered values in percent, with nominal 97.85% coverage for the median under independent continuous observations. An interval containing zero is inconclusive. The [pair summaries](summary.csv) include quartiles and sensitivity to omitting any two rounds. The [policy comparisons](comparisons.csv) include each distinct timed choice against its controls. The flag for both upper ratio bounds at most one is an exploratory check. No observations were removed and no multiple-comparison correction was applied. RSS is the process high-water mark in MiB. Payload tracks requested bytes at instrumented allocation sites.

## How plans were chosen

1. The [build script](../../../../puro-compiler/p13_build.py) reused six frozen modules and completed the factorial design with P11 alone and P10 + P11. All eight choices were legal for this experiment. [Build identities](build.json) distinguish the diagnostics from the timed executables.
2. The [measurement plan](plan.json) fixed the objective, rules, inputs, budgets and comparisons. A [diagnostic probe](../../../../puro-compiler/p13/windows.c) tracked the live requested payload across five windows. The boundaries are entry to planning, ABI lowering, LLVM generation and final output conversion. Each window includes memory live at entry. Earlier allocations can dominate a later window.
3. For each input, the selector saw only the [baseline and single-rule profiles](singles.json). In each window it added the selected rules' individual changes to the baseline, clamped the result at zero and took the maximum over windows. Equal scores prefer fewer rules, then the lower mask. P9, P10 and P11 use masks 1, 2 and 4 respectively. The scalar control first reduces each profile to its global maximum. Both greedy controls require a strict improvement to add a rule and never replace a previous choice.
4. The runner saved the [choices](choices.json) before collecting [combination profiles](joint.json) for this run. The latter record contains the hash of the former. The evaluation enumerated every legal measured combination for each budget. It also tried greedy additions using the measured peaks of adjacent plans. The stage model exactly matched all 260 window values and all 52 peaks of the four combined variants on the 13 emission inputs. Additivity here is an empirical property. Two transformations that change the same allocation or move a peak within a window can break it.

The [selector](../../../../puro-compiler/p13/search.cl) walks subsets in increasing rule order. It checks prices, prerequisites and exclusions before descending. For a lower bound it takes every remaining negative change separately in each window if that rule individually fits the remaining budget. Ignoring combined cost and conflicts can only lower this estimate. A branch is pruned when even this bound loses, including ties that require more rules. The initial result is the baseline. A zero visit limit keeps it. Exhausting the visit limit returns the best plan seen and marks the result incomplete.

The six visits include the baseline. Thirteen of 39 searches stopped early. Full enumeration certified all 39 choices afterwards. At six visits all six rule orders reached the minimum for all three budgets. At five visits with a two-rule limit only 64 of 78 input and order pairs did so. The [sensitivity sweep](sensitivity.csv) covers limits one through eight and [records each result](sensitivity.json).

One fresh selector process took **4.445 ms** for the batch of 39 decisions including launch. This excludes building candidates and profiling the same inputs four times. Each price represents one enabled rule. P13 supplies no estimate of build seconds from that price. Earlier P9–P11 measurements were already available. These are familiar inputs and the experiment trains no model.

## Correctness and limits

- **Composition.** The [P9 release policy](../p9/README.md#restricting-the-rule-to-infrequent-calls) changes functions 5, 6 and 631. P10 changes 328 and P11 changes 658. Applying the three complete P9 body replacements to each new module must recover the corresponding reviewed P11 module byte for byte. Composing P10 and P11 in reverse order must give the same module with declarations in canonical order. The [P10 equality guard](../../../../puro-compiler/p10/share.c) and [P11 admission checks](../../../../puro-compiler/p11/reuse.c) remain in effect. The original verified graphs outlive both loans. Neither rule transfers ownership of their fields. Module identity, lifetime assumptions and unchanged fallback code limit this argument to the pinned implementations.
- **Selector.** The [independent Python enumeration](../../../../puro-compiler/p13_search.py) checks six hand-written and 576 seeded synthetic cases, including conflicting rules, prerequisites, different costs, ties and neutral first steps. With sufficient visits the Clust search matched all 582 reference plans. At six visits it matched only **434/582**, with 257 searches cut short. Unrestricted greedy selection matched 537 of those reference plans with a different evaluation budget. The [two builds](selector.json) with PURO off and optimized gave identical results over repeated runs. Six visits do not guarantee optimality in general.
- **Compiler output.** Each variant reproduced [109 C7 results](checks.json), including 101 successes and eight expected refusals. All 296 diagnostic runs over 13 emission and 24 syntax or checking inputs matched their output hashes, with zero tracked payload left at exit. P10 equality counts and P11 reuse decisions matched the prior experiments wherever enabled.
- **Recovery.** The [fault tests](../../../../puro-compiler/p13_fault.py) exercise each newly composed variant on both router inputs and Todo Postgres. They cover normal execution, forced ABI rejection, driver retry, unwind with both owned and borrowed graphs present, declining all loans and declining the first loan. The [traces](recovery.json) match the corresponding P11 outputs and event counts. The diagnostic C export returns 119 on the injected unwind after cleanup. The uninstrumented variants also match prior explanation streams in off, analyze and optimize modes.
- **Native behavior.** The [native suite](native.json) checks both new combinations and the plan selected with up to three rules on each of the 12 smaller inputs. It compares emitted LLVM, executable status and output, using the existing C client for router and Todo objects. Native execution is outside the timing comparison.

## Decision

Keep the five-window model as a control for P14. Compare it with greedy selection and bounded search on separate projects, account for profiling and build costs and check for regressions in both RSS and time. The two-rule case justifies testing a search that can revise early choices. The three-rule result provides no evidence that search alone improves on stage-aware greedy selection. P12 and the [six deferred experiments](../../../../puro-compiler/deferred-experiments.md) remain outside this run.

## Reproduction

From the repository root with Python 3.9 or later and assertions enabled, validate the saved records and regenerate the CSV summaries.

```sh
lab=performance/puro-compiler
python3 -B "$lab/p13_verify.py"
```

For a fresh run, reproduce [P11 and its prerequisites](../p11/README.md#reproduction) first. Preserve those results, modules, binaries and environment variables. Use a fresh results directory and run serially on an idle machine. Scratch objects stay under `target/puro-compiler/p13`. The replay option reruns the Clust selectors and the order sweep.

```sh
lab=performance/puro-compiler
export PURO_P13_DIR="$(mktemp -d "$PWD/target/puro-compiler/measure-p13.XXXXXXXX")"
python3 -B "$lab/p13_build.py" &&
python3 -B "$lab/p13_search.py" &&
python3 -B "$lab/p13_measure.py" &&
python3 -B "$lab/p13_sensitivity.py" &&
python3 -B "$lab/p13_native.py" &&
python3 -B "$lab/p13_fault.py" &&
python3 -B "$lab/p13_verify.py" --replay
```
