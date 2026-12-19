# Sequential local aliases in COLI

19 December 2026 · Apple Silicon (apple-m3 target), macOS ARM64, Apple Clang 21.0.0, Rust 1.100.0 · [Reproduction and metric definitions](../../../coli-local-aliases/README.md) · [Task and limits](../../../../docs/todo/coli-local-aliases.md)

**All 169 previously emitted native modules produced byte-identical LLVM IR and ARM64 objects.** Neither the ordinary type checker nor emission entered the new proof on any of their successful baseline inputs. The three newly accepted kernels produced the same objects as their single-name implementations. The additional work is observable during compilation when a live alias conflicts with a write.

## Scope of the implementation

The usual COLI conflict check runs first. For a live, named borrow of a whole local object, a synchronous operation may be proven sequential. The extra proof reuses the known origin and existing return facts. It keeps temporary argument loans active across calls. It does not change the ownership contract, representation, PURO selection, runtime or cleanup.

The motivating program returns **22**. After `increment` and `foo` the forwarded counter reads 8. The `[Clone]` values stay independent at 5 and 9. Native and Rust frontends agree with PURO on and off. The interpreter and optimized generated Rust also returned 22. Tests check one destructor invocation on normal return and panic, reverse cleanup on early return, alternating writes in branches and loops, alias rebinding, read-only promotion, ambiguous origins, owner replacement and conflicting argument orders. The LSP test covers live edits and diagnostic recovery.

## Baseline compatibility

Both release CLIs used the P8-rounded, P9, P10 and P11 bootstrap optimizations and the same runtime archive. The reference revision is `151c450`. Source paths and flags were identical in both runs. PURO was the default throughout the performance study. Cross-mode tests used `--coli-only` separately.

| Observation | Result |
| --- | ---: |
| Input paths including assembled modules and documentation copies | 185 |
| Distinct top-level source hashes | 140 |
| Inputs accepted by both checkers | 177 |
| Inputs accepted by both native emitters | 169 |
| Changed statuses, stdout or diagnostic hashes | 0 |
| Extra proof entries across successful baseline checks and emissions | 0 |
| Changed allocation profiles | 0 |
| Changed native LLVM IR or object files | 0 |

All tracked Clust sources containing a `main` entry are included, using the staged versions of the six compiler probes. The C7 path inventory contributes 109 tests. The classes example comes from this checkout. The inventory includes separate documentation paths for the same sources. Modules consumed by an application or the compiler are checked as dependencies.

Eight paths fail type checking in both versions. Two are Todo fragments whose complete applications are included separately. Two are legacy syntax fixtures, two exercise invalid cast or element types, and two are unsupported nested-array borrowing patterns. Eight other paths pass checking but cannot lower natively. These are the weak-identity, file-read, file-write and TCP-echo programs plus their documentation copies. Both Rust-backed builds returned the same results for all eight, including file content checks and a loopback connection. [Fallback observations](fallback.jsonl) are separate from native timings.

The native checks use explicit overflow checking. Nine arithmetic benchmarks deliberately overflow under these flags. Both compilers report the same faults. Their runtime timings use wrapping arithmetic as required by those workloads. [Faults and completed runs](checked-faults.json) and [wrapping object hashes](wrapping.json) cover these cases. The Todo peers exercise real application code with deterministic data and no live database.

## Compilation and memory

The measurements below are paired median changes across paths. A positive duration means a slowdown. [Per-input measurements](corpus.csv) include old and new duration, CPU time, RSS, request counts and live bytes. [Summary](summary.json) includes a second calculation excluding documentation paths.

| Stage | Paths | Elapsed time | 95% interval | CPU time | Peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: |
| Type and ownership checking | 177 | −0.645% | −0.889% to −0.366% | −0.324% | −0.280% |
| Emit LLVM IR | 169 | −0.553% | −0.745% to −0.266% | −0.144% | −0.068% |
| Through object generation | 169 | +0.095% | −0.115% to +0.300% | −0.029% | 0.000% |
| Application execution | 169 | −0.006% | −0.294% to +0.136% | −0.048% | 0.000% |
| Application execution at least 20 ms | 43 | −0.029% | −0.156% to +0.258% | −0.048% | 0.000% |

Probe results agree exactly, including all 196,146,659 allocation and reallocation requests across the successful checks and 245,693,264 across successful LLVM emissions. The largest observed live allocation total was 911,676,293 bytes on both revisions. Cumulative requests include memory reused and freed throughout a compilation. These counters cover the generated compiler module. They do not include the CLI shell or Clang.

RSS varies even with identical allocation traces. For the large IR smoke probe the median `check` RSS rose from 1,031 to 1,218 MiB. The compiler program's LLVM emission went from 1,445 to 1,391 MiB and its elapsed time went from 19.63 to 20.70 s. These two-pair figures are signals for follow-up. The single end-to-end object sample for the compiler program was 55.55 versus 55.66 s. Three large compiler inputs have too few repetitions for a reliable per-input threshold decision. Background test and build activity overlapped some compilation measurements. Small timing deltas here are specific to this run.

A [follow-up on the IR smoke probe](rss-recheck.json) added four pairs with the workspace tests finished. Across the six pairs the median process peak was 1,053.6 MiB on the old compiler and 1,238.7 MiB on the candidate. The median paired increase was **17.19%** with a wide 95% interval of +0.17% to +18.57%. Peak live bytes in the separate allocator probe, the request count and the cumulative requested bytes were identical, with zero extra proof entries. A separate [12-pair RSS investigation](rss/README.md) measured **+0.17%** with a 95% interval of −4.78% to +5.26%. Both drivers produced the same ordered allocation and lifetime digest. Repeated runs of the same executable showed large changes in reusable and compressed pages. The original measurements have no VM time series.

The largest positive estimate among longer workloads was `tasks1_shadow` at +3.16%. A [30-pair repeat](subset.jsonl) yielded +0.91% with a 95% interval of −1.74% to +2.05%. This does not establish a slowdown. The upper limit narrowly crosses the 2% threshold.

All 169 application pairs agreed on exit status, stdout and stderr. The measured median durations for `point_step` were 110.82 and 110.56 ms. For `array_axpy` they were 174.84 and 174.89 ms. Both workloads had the same object bytes on the two compilers. Among the 43 longer programs, none had a lower 95% time bound above +2%. Excluding documentation paths, median execution changed by +0.047% with a 95% interval of −0.359% to +0.252%.

## New source programs

The reference checker rejected each with `E0381`. Each implementation was compared with one independent 64-bit calculation on 504 short inputs per program, including empty loops and unrolling boundaries. All five binaries per program must agree again on each timed input. The [common C harness](../../../coli-local-aliases/harness.c) times one computation and excludes process startup. The Clust and Rust object builds use the host CPU and level 3 optimization. Rust uses a single codegen unit, abort-on-panic and checked arithmetic. The hand-written ARM64 functions use shifted XORs, rotates and eight iterations per loop with a remainder path.

| Program | Clust ns/iteration | Rust ns/iteration | ARM64 ns/iteration | Clust vs Rust | Clust vs ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: |
| [Read and write through two names](../../../coli-local-aliases/local.cl) | 1.590 | 1.591 | 1.565 | −0.38% | −0.11% |
| [Alternate two writable names](../../../coli-local-aliases/alternate.cl) | 1.321 | 1.316 | 1.047 | +0.10% | +23.77% |
| [Forward through two calls](../../../coli-local-aliases/forward.cl) | 1.300 | 1.308 | 1.332 | −0.03% | −1.35% |

The percentages use paired ratios. The absolute columns are independent medians. All three Clust-to-Rust time intervals include zero. In the alternating case, the ARM64 implementation updates `y ^ n` independently of the left-lane update and unrolls the loop eight times. The measured Clust time penalty relative to this combination was 23.77% with a 95% interval of 21.55% to 26.12%. The experiment does not separate scheduling from unrolling.

The controls isolate alias cost. All three Clust kernels have the same object bytes as both single-name versions. Their inner loops use registers and contain no allocator calls. No additional application allocations, reference counting or dynamic borrow checks were emitted. Relative to the new compiler's single-name control the paired time changes were +0.08%, +0.34% and −0.25%. Each upper 95% bound is below +2%. Median peak RSS matched the control in every case. See [runtime and RSS intervals](kernels.csv).

## Compile-time cost of a live alias

The first comparison is against the equivalent single-name program compiled by the new compiler. The difference includes the alias binding, its uses and the conflict proof. Source size and MIR size differ in these pairs.

| Program | Proof entries during check | Object build | Rebuild after edit | IR emission peak RSS | Compiler live peak during emission | Extra requests during emission |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Local | 3 | +2.92% | +0.80% | +1.53% | 245,956 → 259,154 B | 1,151 |
| Alternating | 2 | +0.54% | −1.49% | +0.76% | 287,443 → 301,131 B | 735 |
| Forwarding | 2 | +0.94% | −0.06% | +2.27% | 326,896 → 388,744 B | 1,465 |

Object generation stayed within the proposed +15% budget on these three programs. Peak compiler RSS stayed within +20%. On these small inputs a few additional MIR operations account for a visible share of compiler allocation requests. Emission requests rose by 226,183 to 599,875 cumulative bytes. The [compiler table](kernels-compiler.csv) contains all controls, paired intervals and edited cases.

The [sequence experiment](sequence.json) holds the operation count and code size fixed. Only the position of `let alias = relay(counter);` changes. With the declaration after all writes the old proof succeeds. With the declaration before the writes each distinct call site needs one extra proof. This isolates a scaling risk. A loop with many dynamic iterations and one call site checks that site once.

| Written call sites | Check time | 95% interval | Object build | 95% interval |
| ---: | ---: | ---: | ---: | ---: |
| 1 | +1.64% | −2.22% to +7.69% | −1.20% | −2.59% to +1.93% |
| 16 | −0.91% | −3.99% to +1.84% | +0.88% | −0.39% to +1.87% |
| 64 | +3.56% | −0.56% to +7.10% | +0.33% | −0.64% to +0.79% |
| 256 | +9.62% | +7.62% to +10.78% | +1.46% | +0.40% to +2.50% |
| 512 | +18.01% | +16.35% to +19.68% | +2.44% | +1.41% to +4.16% |

At 512 sites the median check went from 16.18 to 19.20 ms. The two forms had the same peak live allocation total of 18,795,083 bytes. The earlier alias led to 9,733 more allocator requests and 2,867,488 more cumulative bytes. Object generation went from 183.64 to 188.57 ms. The isolated checking change exceeds 15%. A full object build remains within that margin.

The current implementation scans the function for unsupported descriptor uses at each conflict. A useful next optimization is to classify a binding's uses on its first eligible conflict and reuse that result for the same verified MIR. Owner, overlap and permission checks still belong at each operation. Building an index on every previously successful function would violate the compatibility goal.

## Verification and raw data

- Workspace suite passed 548 tests. The three new CLI integration tests and the normally ignored arithmetic comparison passed separately. Grammar, framing and live LSP tests passed.
- A two-generation self-build produced byte-identical compiler IR with SHA-256 `8075f22e545b46c383a0e8ed9dcb512765000f2c687f2f5e4671bb070e1a5099`.
- [Reference](old.json) and [candidate](new.json) include diagnostics, IR hashes and allocator observations. [Reference objects](objects-old.json) and [candidate objects](objects-new.json) provide the object hashes.
- [Compilation samples](compilation.jsonl), [object generation](objects.jsonl), [execution samples](runtime.jsonl), [new kernels](kernels.json) and [sequence builds](sequence-build.json) retain the paired observations.
