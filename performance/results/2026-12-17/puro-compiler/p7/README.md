# P7 allocation attribution and P8 buffer reuse pilot

17 December 2026 · macOS ARM64 · [frozen C8 compiler](../../../../puro-compiler/checkpoints/c8/build.json) · [C9 baseline](../README.md)

Two expressions in [returns.cl](../../../../../compiler/src/coli/returns.cl) accounted for **84.62% of requested bytes** while compiling the Clust compiler to LLVM. At the first expression a vector grows by doubling. At the second a temporary copy is allocated inside a loop. The same expressions account for 84.51% of the Todo PostgreSQL check. They account for just 5.07% on Graph.

A diagnostic build reused freed vector-copy buffers inside the same caller activation. On the full compiler workload it avoided **8,134,485 allocator requests and 39.79 GB of cumulative requested payload**. The resulting LLVM IR matched the frozen module. The measured peak including retained buffers was unchanged. These runs measured requests, with no timings or process RSS comparison. The production compiler, the Clust port and the application runtime are unchanged.

## P7 findings

All sizes below use decimal MB and GB. One request for a resized buffer counts its entire new size. Totals reflect activity over the whole process. They do not measure simultaneous occupancy, bytes physically copied or memory obtained from the OS.

| Workload | Total requested MB | `visit` push MB | `analyze` copy MB | Combined share |
| --- | ---: | ---: | ---: | ---: |
| Compiler source, emit LLVM | 175,283.09 | 108,528.12 | 39,800.05 | 84.62% |
| Todo PostgreSQL, check | 755.65 | 490.14 | 148.43 | 84.51% |
| Renamed router, check | 755.65 | 490.14 | 148.43 | 84.51% |
| Reordered router, check | 755.99 | 490.31 | 148.57 | 84.51% |
| Todo HTTP, check | 397.70 | 232.86 | 75.98 | 77.65% |
| Lexer and cursor test, check | 615.76 | 238.18 | 112.30 | 56.92% |
| Database, check | 144.56 | 21.47 | 13.37 | 24.10% |
| Graph, check | 46.55 | 1.38 | 0.98 | 5.07% |
| Function chain of 256, check | 34.29 | 0 | 0.26 | 0.75% |

### Growing the successor state

In `visit`, MIR function 785, block 98, site 543, the merge of a previously visited successor appends one index per input slot.

```clust
while i<output.len() {
    let old = states[target].slots[i];
    let value = merged(facts,old,output[i]);
    if value!=old { changed = true; }
    next.slots.push(value);
    i += 1;
}
```

The emitted `usize` push starts at capacity four and doubles when full. On the full compiler, 4,873,140,822 pushes produced 7,416,060 first requests and 53,808,885 resizes. Together they requested 108.53 GB. The largest single request was 32,768 bytes. On Todo PostgreSQL the same site produced 69,840 first requests and 463,912 resizes. Growth alone requested 487.91 MB. In the full run only 398,706 of the 7,416,060 buffers were freed before the recorded caller returned. The rest can live in the successor states. Blindly recycling the previous result on every iteration would be unsafe.

The current [reservation rule](../../../../../compiler/core/src/puro/regions.rs) starts with a fresh local vector and [requires a literal loop limit](../../../../../compiler/core/src/puro/ranges.rs). Here the destination is a field of a newly constructed state and the bound is a runtime length. For these successful traces, one exact request per populated vector would use 38.99 GB for the pushed indices (4,873,140,822 × 8). The difference of 69.54 GB is an arithmetic estimate only. A real plan must prove stable length, a fresh empty field on that path, exactly one append per iteration, no intervening capacity observation and preserved faults and cleanup. It must handle zero length, early exit, overflow and failure to reserve. No reservation rule was changed.

### Copying the outgoing facts

In `analyze`, function 786, block 294, site 522, `var output = states[id].slots.copy()` takes a temporary snapshot before updating facts and visiting one or two successors. Every one of its 8,136,854 allocations on the full workload was freed within the same invocation of `analyze`. There were 8,123,974 opportunities to reuse an equal-sized buffer at this site. On Todo PostgreSQL the counts were 73,780 and 73,593. The different `output.copy()` in `visit`, site 541, stores a new state that outlives that helper. The counters distinguish the two copies even though both call the same specialized vector routine.

### Phase attribution

The [earlier diagnostic timings](../diagnostics.json) pointed to repeated checking and result inference. On Todo PostgreSQL, the dynamic subtree under `bodies.feedback` requested 477.33 MB and the separate subtree under `validation.Checked.new` requested 252.64 MB. On the full compiler workload they requested 100.19 and 64.52 GB respectively. These inclusive values overlap the site attribution in the table. Adding the two views would double count requests.

## P8 pilot

The [selection rule](../../../../puro-compiler/p8_trial.py) identifies calls to the standard vector copy operation in a cycle of the post-ABI control-flow graph. It selected 14 static sites solely from the graph and callee information. No source name, site number or measured threshold selects a candidate. The [diagnostic allocator](../../../../puro-compiler/p8_reuse.c) permits a single spare per live caller invocation with a process-wide payload limit of 32 KiB. It receives buffers only through an actual free. A hit requires the same caller invocation, call site and byte size. Resized blocks are excluded. Frame exit releases the spare. The cache keeps raw storage only. Element copying and destruction still run.

The control runs the same instrumented object with a zero-byte limit. The pilot has an effect on 25 of the 37 workloads. All 12 syntax-only checks have zero hits. The full run used at most 20,872 spare bytes at a time. Both modes ended with zero live and zero retained payload. The peak reported below includes any retained spare. It matched the control in every case.

| Workload | Requests before → after | Requested MB before → after | Reduction | Peak payload MB |
| --- | ---: | ---: | ---: | ---: |
| Compiler source, emit LLVM | 159,222,724 → 151,088,239 | 175,283.09 → 135,489.25 | 22.70% | 1,577.97 |
| Todo PostgreSQL, check | 1,070,254 → 996,661 | 755.65 → 607.27 | 19.64% | 12.30 |
| Todo HTTP, check | 681,558 → 641,352 | 397.70 → 321.77 | 19.09% | 10.53 |
| Lexer and cursor test, check | 1,661,760 → 1,575,536 | 615.76 → 503.60 | 18.22% | 23.70 |
| Database, check | 633,700 → 617,063 | 144.56 → 131.23 | 9.22% | 9.46 |
| Graph, check | 260,625 → 257,692 | 46.55 → 45.58 | 2.08% | 3.64 |
| Literal of 4,096 elements, check | 156,697 → 156,669 | 27.96 → 27.96 | 0.006% | 4.40 |

The full run retained all logical requests, copies and checks. Of the 39,793,842,984 payload bytes served by the cache, 39,793,743,040 came from site 522. Reducing the number of allocator calls alone may have little impact on elapsed time. The ordinary system allocator can already reuse freed blocks. This single-threaded experiment adds counters and dynamic checks and does not model allocator failure, cancellation, reentrancy, address exposure or concurrent execution. A production PURO rewrite still needs static lifetime and escape proofs and independent validation, followed by uninstrumented performance measurements.

## Method and evidence

The primary measure is cumulative requested payload. The secondary measures are request count and peak live payload, including any spare in the pilot. Each pass runs 12 C9 inputs through `syntax`, `check` and `emit-llvm`, plus `emit-llvm` on the whole Clust driver project. These are separate processes with `CLUST_PURO=optimize`, `--release --overflow-checks=on` and no external tools on `PATH`. The [run manifest](plan.json) identifies the control, input digests, compiler, exporter and counter. The parent [C9 report](../README.md) records the machine and measurement limits.

1. A disposable copy of the matched Rust host exports the compiler's post-ABI MIR call sites, successors and source spans. Its LLVM output must match C8 before using the map. The [site index](sites.csv) links 8,299 direct calls that can reach one of the 93 allocating helpers to source expressions. `in_cycle` marks membership in a control-flow cycle, including self-edges. It gives no trip count or guarantee of repeated execution.
2. The [profiler](../../../../puro-compiler/p7_profile.py) instruments a copy of the frozen LLVM module before Clang optimization. The [counter](../../../../puro-compiler/p7_probe.c) intercepts its explicit `realloc` and `free` calls. The diagnostic headers, C file adapter, allocator internals and unrelated library allocations are outside these numbers. The counter follows the synchronous call stack through standard library wrappers and charges a request once to the innermost application site.
3. For each of the 36 existing observations the [totals](totals.json) must match [C9](../allocations.json) in request count, cumulative bytes, peak, final live bytes and output SHA-256. For the full compiler an independent aggregate probe supplies the same checks. The output was 195,556,369 bytes with SHA-256 `0532b499771dd0f56116dafbed8d4bf1d4278400aad445e9c20f2a71cf161935`. The pilot also checks logical totals and output hashes for both budgets.
4. The [summary](summary.csv) and [20 highest-volume sites per case](hotspots.csv) are derived from the [raw counters](counters.csv). The [pilot manifest](reuse/plan.json), [paired measurements](reuse/results.csv) and [hits by site](reuse/sites.json) record the cache experiment separately.

| Counter | Meaning |
| --- | --- |
| `calls` | Executions of the call expression, including those without an allocation |
| `fresh`, `resizes` and corresponding byte columns | Exclusive counts and new payload sizes at this site |
| `inclusive_count`, `inclusive_bytes` | Traffic during the entire nested call, which can also appear in its callers |
| `largest`, `peak` | Largest request and peak sum of live sizes last charged to this site. Site peaks need not coincide |
| `local`, `released_bytes` | Lifetimes freed while the original caller is active, and final sizes of all freed lifetimes attributed to the original site, respectively |
| `repeats`, `repeat_bytes` | Fresh requests matching the last local release by site, caller invocation and size. Each release can match at most once. These observations are separate from actual cache hits |

Two executions of the measurement series produced byte-identical site indexes, raw counters, totals, rankings, summaries, pilot measurements and per-site hit counts. Between runs we made the counter's zero initialization explicit and removed a temporary progress file. The probe source digest and dependent manifest digest changed. The executable hashes stayed the same.

## Reproduction

From the repository root, verify saved data with Python 3.9 or later, assertions enabled, and Clang. This regenerates both summary tables, checks cycle detection on all 512 three-node graphs and an 8,192-node chain, and runs C controls for overlapping lifetimes, sizes, sites, resizing, escaping buffers, nested calls and the retention limit.

```sh
lab=performance/puro-compiler
python3 -B "$lab/p7_verify.py"
```

For a fresh measurement, first follow [C7 and C8 reproduction](../../../../puro-compiler/README.md#c7-and-c8-reproduction) on the pinned toolchain. Keep `work` set to the verified bootstrap directory. Run the steps serially because the instrumentation scratch directory is shared. The output directory below leaves the published data intact.

```sh
lab=performance/puro-compiler
export PURO_BOOTSTRAP_DIR="$work"
export PURO_P7_DIR="$(mktemp -d "$PWD/target/puro-compiler/p7-repeat.XXXXXXXX")"
python3 -B "$lab/p7_map.py" &&
python3 -B "$lab/p7_profile.py" &&
python3 -B "$lab/p7_measure.py" &&
python3 -B "$lab/p8_trial.py" &&
python3 -B "$lab/p7_verify.py"
```
