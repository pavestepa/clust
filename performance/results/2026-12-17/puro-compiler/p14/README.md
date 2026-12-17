# P14. Can PURO rank plans on a new project?

18 December 2026 · macOS ARM64 · [P13 comparison](../p13/README.md) · [checkpoint record](../../../../../docs/native-compiler-checkpoints.md)

**With room for two rules, the calibrated search selected a minimum-peak plan on all nine held-out applications.** The best fixed pair on the calibration set did so on two. The median reduction in peak tracked payload against that fixed pair was **5.33%**. The largest was **10.66%** on radix sort.

**The compiler itself exposes a failure.** When its profile was removed from calibration, the remaining projects suggested P10 + P11. That leaves 1,577.97 MB live at the peak. P9 + P10 needs 1,044.93 MB. The gap is **51.01%**. Keep the selector experimental. The Rust host, the Clust port and the production planner are unchanged.

## What was frozen

[P13](../p13/README.md) fed four measured profiles of the current input into a bounded search. P14 estimates those costs from other projects. The [calibration script](../../../../puro-compiler/p14_calibrate.py) reads only earlier results. The [model](model.json), [protocol](plan.json) and [choices](choices.json) were written before measuring any test variant in P14. The [diagnostics](diagnostics.json) link back to the exact choices and commands through hashes.

- The nine calibration inputs are branches, chain, compiler, database, generics, graph, invoice, literal and Todo Postgres. The cursor test, both router derivatives and Todo HTTP were excluded to avoid counting close relatives separately.
- [Four new Clust and Rust pairs](../../../../puro-compiler/p14/) exercise a calendar, interval coverage, a postfix evaluator and a run counter. Five existing applications are [Levenshtein distance, histogram, radix sort, prime sieve](../../../../parity/) and [LogQuery](../../../../logquery/). The latter five were known from older compiler tests. None supplied P14 calibration data.
- The [case definitions](../../../../puro-compiler/p14_cases.py) specify each edit, request and independent expected output. Edits change the work week, interval count, arithmetic, run savings, problem sizes or alert threshold. Clean inputs are primary. Edits exercise stability on the same nine projects.
- Rounded P8 is the baseline. P9 shortens selected lifetimes, P10 shares matching physical graphs and P11 reuses verified planning inputs. One rule costs one slot. Two slots are primary because P13 found differences between search and greedy selection there. One and three slots are diagnostic controls.

## Calibrating the cost table

Each input contributes its five stage peaks for P8 and the three single-rule runs. Divide each value by that input's P8 peak. Split the calibration inputs by whether the entry source contains the bytes `Array<`. Take the median per stage and variant within each group. Store scores in millionths of that input-relative scale. These scores predict an ordering. They have no units of seconds or bytes.

The [selector in Clust](../../../../puro-compiler/p14/choose.cl) reads the entry source, chooses one of the two frozen tables and runs the unchanged [P13 search](../../../../puro-compiler/p13/search.cl). It adds changes to the corresponding stages before taking their maximum. It visits at most six plans, including the baseline. Equal peaks favor fewer rules, then the lower mask. The guard checks in each prebuilt compiler stay active. No neural model, target-specific profile, file name or project lookup enters the selection.

| Rule limit | No marker, 5 calibration inputs | Marker present, 4 inputs | Best fixed calibration plan |
| --- | --- | --- | --- |
| 1 | P9 | P9 | P9 |
| 2 | P9 | P10 + P11 | P9 + P10 |
| 3 | P9 | P9 + P10 + P11 | P9 + P10 + P11 |

The fixed control can see **all** calibration combinations. It minimizes the mean relative excess over the best measured peak per calibration input. The selector only uses single-rule profiles and P8 for its scores. Both Clust builds of the selector agreed on ten scanner checks. Independent enumeration confirmed the six table and budget decisions, including the two searches that reached the visit limit.

## Held-out rankings

| Maximum rules | Bounded medians | Fixed plan | Pooled medians | Greedy by stage | Group means | Single peak | Same-input profiles |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 9/9 | 9/9 | 9/9 | 9/9 | 2/9 | 9/9 | 9/9 |
| 2 | 9/9 | 2/9 | 2/9 | 2/9 | 2/9 | 2/9 | 9/9 |
| 3 | 9/9 | 9/9 | 2/9 | 9/9 | 9/9 | 2/9 | 9/9 |

Counts credit any tied minimum. The edited versions gave the same counts. Pooled medians ignore the marker. Greedy selection adds the best next rule without backtracking. Group means replace each median with its arithmetic mean. The single-peak control collapses each calibrated stage vector before greedy selection. The same-input diagnostic uses the four measured profiles of the test input with exhaustive model enumeration. Only the two-rule median selector was dispatched live.

The [rankings](ranking.csv) also check the order beyond the winning plan. Of 189 pairwise comparisons at the two-rule budget, 32 had equal measured peaks. Of the 157 remaining pairs, 153 were ordered correctly, two were reversed and two tied in the model. All four errors occurred on the postfix evaluator. The [selections](selection.csv) retain every comparator and the gap to the exhaustive minimum.

| Clean input | Calibrated plan | P9 + P10 peak, bytes | Selected peak, bytes | Reduction |
| --- | --- | ---: | ---: | ---: |
| Calendar | P9 | 553,956 | 553,956 | 0.00% |
| Interval coverage | P10 + P11 | 3,527,583 | 3,456,853 | 2.01% |
| Postfix evaluator | P10 + P11 | 4,091,268 | 3,820,388 | 6.62% |
| Run counter | P9 | 269,613 | 269,613 | 0.00% |
| Distance | P10 + P11 | 5,526,635 | 5,175,464 | 6.35% |
| Histogram | P10 + P11 | 3,620,670 | 3,530,637 | 2.49% |
| Radix sort | P10 + P11 | 6,255,842 | 5,589,049 | 10.66% |
| Sieve | P10 + P11 | 4,835,357 | 4,434,712 | 8.29% |
| LogQuery | P10 + P11 | 9,539,502 | 9,031,035 | 5.33% |

A fixed pair chosen **after** seeing these nine cases would be P10 + P11. It reaches seven minima and misses by up to 13.09% on the other two. The calibration winner P9 + P10 averaged 5.01% above the held-out minimum. With three rules the fixed triple already attains every minimum, so the extra search buys no peak reduction here.

## Where the ranking fails

The [leave-one-out check](leave-one-out.csv) recalculates both the score table and the bounded decision for each omitted calibration input, using only the other members of its group. The compiler at the two-rule limit was the only miss in 27 decisions. The **51.01%** gap comes from the finish phase, which P10 and P11 both leave intact. The calibrated array table expects emission to set the baseline peak. P9 must shorten lifetimes first on the compiler. With all three slots available, the search recovers the P11 triple.

The [secondary suite](stress.csv) checks every accepted example from the frozen C7 inventory. Those examples had previously been tested for correctness. Their peaks did not enter the cost tables. Of 39 examples, the live policy reached **29** minima and the fixed pair reached **33**. Head to head, live won five, tied 24 and lost ten. Its mean gap to the minimum was 3.11% against 0.76% for the fixed pair. The largest miss was 19.18% on `clust_closures`. The [raw observations](stress.json) also include all four expected refusals. Outputs and diagnostics matched C8 throughout.

The [spelling tests](../../../../puro-compiler/p14_stress.py) expose a separate problem. Changing only the case of one letter in a trailing comment switched the selected plan, even when every variant's peak and output stayed identical. Inserting a space before the angle bracket also changed the raw detector's answer.

| Change to the input | Raw detector's excess over the two-rule minimum |
| --- | ---: |
| Calendar comment contains `Array<` | 13.09% |
| Run counter comment contains `Array<` | 10.45% |
| Postfix evaluator uses `Array <` | 7.09% |
| Interval coverage uses `Array <` | 4.08% |

A [second selector](../../../../puro-compiler/p14/lexical.cl) uses the Clust port's lexer and cursor to recognize the two tokens. It corrected all four spelling changes and passed eight additional lexical checks. Its [77 decisions](tokens.json) left all original application and example choices intact, including the ten example misses. This follow-up tests accuracy only. The build figures below include the original byte scanner.

**Decision.** Keep P9 + P10 as the fixed two-rule reference and the P11 triple as the three-rule reference. Use the calibrated selector only as an experiment. A follow-up should test whether existing compiler facts about output size, live graphs and returned views predict the limiting stage on a fresh project split. Reuse those facts inside the compiler to avoid starting a separate process. Keep the compiler and the failing examples as regression cases. P12 and the [six deferred experiments](../../../../puro-compiler/deferred-experiments.md) remain separate.

## Build budget

The [build ceiling](../../../../../docs/native-compiler-checkpoints.md#build-time-and-code-size-budget) is 1.50 times the smaller of the ordinary Rust and planning-disabled Clust medians, independently per clean build and edit. The numerator includes source scanning, selection, process dispatch, compilation and linking. Rust here compiles the corresponding Rust application.

| Case | Live, ms | Clust off, ms | Rust, ms | Checked Rust, ms | Live / faster reference | Live / direct |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| calendar-clean | 169.46 | 165.26 | 263.93 | 86.65 | 1.025 | 1.028 |
| calendar-edit | 168.87 | 161.70 | 263.09 | 87.84 | 1.044 | 1.031 |
| distance-clean | 90.44 | 82.17 | 102.92 | 106.98 | 1.101 | 1.089 |
| distance-edit | 90.42 | 83.09 | 99.56 | 102.77 | 1.088 | 1.093 |
| histogram-clean | 71.79 | 68.96 | 76.13 | 75.20 | 1.041 | 1.060 |
| histogram-edit | 75.86 | 68.35 | 74.73 | 71.81 | 1.110 | 1.164 |
| intervals-clean | 81.31 | 73.89 | 83.22 | 85.58 | 1.100 | 1.087 |
| intervals-edit | 77.91 | 72.27 | 82.02 | 85.32 | 1.078 | 1.063 |
| logquery-clean | 168.10 | 147.25 | 113.43 | 111.52 | 1.482 | 1.062 |
| logquery-edit | 164.70 | 146.61 | 112.16 | 111.90 | 1.469 | 1.057 |
| postfix-clean | 81.13 | 75.50 | 81.32 | 84.03 | 1.075 | 1.108 |
| postfix-edit | 79.35 | 73.63 | 79.68 | 82.14 | 1.078 | 1.076 |
| radix-clean | 108.07 | 90.04 | 99.48 | 99.75 | 1.200 | 1.057 |
| radix-edit | 107.91 | 88.98 | 98.08 | 99.60 | 1.213 | 1.067 |
| runs-clean | 56.17 | 51.02 | 68.89 | 68.91 | 1.101 | 1.143 |
| runs-edit | 54.04 | 48.17 | 69.92 | 69.94 | 1.122 | 1.110 |
| sieve-clean | 84.63 | 74.57 | 86.01 | 85.10 | 1.135 | 1.067 |
| sieve-edit | 85.30 | 75.25 | 87.95 | 85.06 | 1.133 | 1.064 |

**All 18 cases met the declared median ceiling.** The [build results](build.csv) show the smallest margin on clean LogQuery, 1.482× against ordinary Rust. The paired ratio interval was 1.446–1.581 for clean builds and 1.393–1.518 for edits, both crossing 1.50. Calendar clean, Calendar edit and LogQuery clean exceeded 1.50× when compared separately with checked Rust. Calendar had an unusually large difference between Rust overflow modes, so the two are reported independently.

Compared with invoking the exact same compiler directly, live selection added a median **6.20 ms** across the 18 differences in case medians. The paired time interval showed a slowdown on 17 cases and was inconclusive on one. The overhead includes process launch, reading the source, scoring, shell dispatch and reporting the mask. The comparison cannot assign this cost to search arithmetic alone.

## LLVM emission on clean inputs

The [emission comparison](comparisons.csv) measures the full selection path against the fixed P9 + P10 compiler. The final two columns isolate the driver chosen by the live selector. They omit the selector and shell. Negative changes favor the candidate. Brackets show paired intervals in percent.

| Input | Live RSS | Live time | Direct RSS | Direct time |
| --- | ---: | ---: | ---: | ---: |
| calendar | +0.78% [+0.77, +1.29] | +125.28% [+121.11, +126.66] | +1.16% [+0.77, +1.55] | +2.94% [-2.94, +8.35] |
| distance | -5.94% [-6.06, -5.82] | +22.67% [+20.34, +27.63] | -6.19% [-6.38, -5.93] | -3.11% [-4.54, +2.01] |
| histogram | -3.77% [-4.10, -3.44] | +34.40% [+31.70, +35.14] | -4.10% [-4.10, -3.70] | -1.71% [-3.42, +0.05] |
| intervals | -3.12% [-3.46, -2.77] | +32.71% [+31.06, +34.52] | -3.05% [-3.19, -2.91] | -1.04% [-2.21, -0.88] |
| logquery | -7.79% [-7.93, -7.49] | +12.33% [+10.58, +12.58] | -7.81% [-7.95, -7.70] | -3.62% [-4.19, -3.41] |
| postfix | -5.48% [-5.99, -5.35] | +29.83% [+28.91, +30.76] | -5.48% [-5.71, -5.36] | -3.20% [-4.72, -0.94] |
| radix | -6.69% [-6.84, -6.12] | +20.43% [+19.63, +22.30] | -6.80% [-7.03, -5.92] | -2.59% [-4.15, -0.96] |
| runs | -0.29% [-0.57, +0.29] | +157.06% [+141.48, +174.86] | -0.14% [-0.57, +0.29] | -2.54% [-7.49, +11.42] |
| sieve | -5.75% [-5.97, -5.36] | +28.67% [+25.13, +34.43] | -5.76% [-5.96, -5.48] | -1.19% [-5.85, +1.54] |

Live selection reduced peak RSS on seven inputs, raised it on Calendar and was inconclusive on the run counter. The median of the nine paired RSS changes was **−5.48%**. The live path took longer on every input, with a median change of **+29.83%**. Invoking the selected driver directly improved time on four inputs and gave inconclusive results on five. Direct invocation is a control with free advance knowledge of the chosen driver. The live comparison is the cost of the implemented experiment.

## Measurement and correctness

The [runner](../../../../puro-compiler/p14_measure.py) uses the C8 bootstrap and the eight [P13 executables](../p13/build.json). The diagnostic probes and timing binaries are separate. All 144 diagnostic emissions across nine clean and nine edited cases matched both C8 and the Rust implementation of the Clust compiler. At exit the probes recorded zero tracked bytes live. P10 match counts and P11 decisions agreed across variants. P8, the fixed and selected plans matched C8's IR and explanation streams in off, analyze and optimize modes.

The [raw builds](build/) record one warm-up and ten measured rounds of ten commands per input. The [emission runs](emit/) record one warm-up and twelve measured rounds of twelve commands per clean input. A balanced rotation puts each member of each pair first equally often. Each arm occupies each position once. The clock runs from process launch through exit. Hashes, allocation probes, test execution and preparation of the working directory are outside it. Each command runs as a new process. Bootstrap, building the candidate drivers and offline calibration are one-time prerequisites.

| Label | Command |
| --- | --- |
| live | Shell launcher, Clust source scan, bounded search, then the selected compiler via exec |
| direct | The selected compiler invoked directly, with the choice supplied in advance |
| fixed, base | P9 + P10 and rounded P8 respectively |
| C8, off | Original C8 compiler built with PURO on, targeting optimize or off |
| hostoff | C8 built with host PURO off, targeting optimize |
| matched_off | Same compiler as direct, with target planning off |
| rust, checked | Standalone equivalent Rust application built by rustc with overflow checks off or on |
| R | Rust implementation of the Clust compiler, emitting LLVM for the Clust source |

Clean builds start with only the source files. Each edit restores the exact earlier output for that arm, then writes the changed sources. These standalone tools can rebuild the whole file. Every build includes linking. All 1,980 generated executables ran on the main request. Warm-ups also covered boundary or malformed inputs. The [verifier](../../../../puro-compiler/p14_verify.py) checks the selected mask, output digests, restored products, variant identities, ordering and recorded metrics. The Clust variants within each target mode produced byte-identical executables in each round.

Clust uses release mode and overflow checks. Rust uses edition 2021, optimization level 3 and one code generation unit. The protocol records the revision, toolchain paths, runtime, CPU architecture and compiler hashes. Emission runs without external compiler tools on the search path. The native port uses the same Clang and system linker for application builds. Its adapter exposes PURO explanations. It has no separate per-pass timer for this series.

The [complete measurements](timings.csv) include medians, quartiles and executable sizes. [Paired comparisons](comparisons.csv) use the median of within-round ratios. The intervals use the second and ninth ordered values for ten pairs, or the third and tenth for twelve, giving nominal coverage of 97.85% and 96.14% under independent continuous observations. An interval containing one is inconclusive. The budget uses a ratio of medians as specified in the checkpoint. No rounds were removed and no multiple-comparison adjustment was made.

Payload measures live requested bytes only at the instrumented sites. RSS comes from wait4. It does not sum overlapping compiler, selector and linker memory. The shell reports the chosen mask to stderr, which the runner checks separately. End-to-end results include that dispatch cost. Seven legal two-rule-budget drivers occupy 30.94 MB in total and the selector 50,520 bytes. The two actually selected drivers alone occupy 8.83 MB. These are experimental prebuilt variants on one machine.

## Reproduction

From the repository root with Python 3.9 or later and assertions enabled, regenerate the CSV files from the saved evidence.

```sh
lab=performance/puro-compiler
python3 -B "$lab/p14_verify.py"
```

For a new experiment first reproduce [P13 and its prerequisites](../p13/README.md#reproduction). Keep all earlier result paths, environment variables, compiler builds and the P13 selector. The runner uses a fresh result directory and scratch files under `target/puro-compiler/p14`. Use a quiet machine. Run the scripts serially to keep the timer isolated.

```sh
lab=performance/puro-compiler
export PURO_P14_DIR="$(mktemp -d "$PWD/target/puro-compiler/measure-p14.XXXXXXXX")"
python3 -B "$lab/p14_calibrate.py" &&
python3 -B "$lab/p14_plan.py" &&
python3 -B "$lab/p14_measure.py" &&
python3 -B "$lab/p14_stress.py" &&
python3 -B "$lab/p14_tokens.py" &&
python3 -B "$lab/p14_verify.py" --replay
```

The replay option checks the local toolchain and binaries and reruns the frozen selector decisions and lexical tests.
