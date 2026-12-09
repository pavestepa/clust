# Research: a single active reference

**Date:** 9 December 2026. **Status:** research record on the local branch `research/single-active-reference`; not normative. The experimental rule is behind the `CLUST_EXCLUSIVITY` environment variable and changes nothing when it is unset.

Sources: [SPEC.md](../../SPEC.md) invariant 18 and section 9.5, the [value and class semantics decision](../decisions/value-and-class-semantics.md), the [`var` rebinding research](var-rebinding.md). Benchmarks: [performance/single-active-reference](../../performance/single-active-reference/README.md).

## Question

The proposal: for data that only one thread can use, at any moment only **one** reference to it is active, whether it reads (`let`, a read-only parameter) or writes (`var`). Every other reference to the same data is **frozen** until the active one ends. The goal is to let the compiler state unique access (`noalias`) everywhere, as Rust does for `&mut`, but for reads as well.

The owner's answers for the hard cases:

1. Overlapping references at one call, such as `f(a, a)` or `f(a, a.field)`: a compile error.
2. Aliasing the compiler cannot rule out (elements `v[i]` and `v[j]`, references from containers): implement and compare **(a)** a cheap runtime check and **(b)** dropping `noalias` for those accesses.
3. A reference captured by a closure or held across a suspension point is active for its whole lifetime.
4. `Cell<T>` and weak references are exempt for now.

## Summary

1. **The rule buys no optimization over the current COLI rules.** LLVM's `noalias` only needs writes to be exclusive: two `noalias readonly` pointers to the same object are valid as long as neither is written. COLI already makes every `var` borrow exclusive and keeps every read-only borrow free of writes, and the compiler already emits `noalias` and `noalias readonly` (commit `b8bad10`). Today `add(a, a, o)` with two read-only class parameters compiles to `ptr noalias readonly %a0, ptr noalias readonly %a2, ptr noalias %a4`. The strict rule rejects that call and changes nothing in the code of programs it accepts: the LLVM IR of all 78 corpus programs that still compile is **byte-identical** under the current rule, `strict` and `check`.
2. **It rejects existing programs.** 6 of 43 published examples (each also in `docs/target-examples`) stop compiling, as do 19 of 371 workspace tests. Every failure is a read of an owner or alias while another read-only alias is still used: `let alias = item; ... item.value + alias.value`, `same_identity(base, cat)`, a holder keeping a read-only alias while the owner is read.
3. **The useful part is case 2, and it is the opposite of a restriction.** Today `f(v[i], v[j])` with two `var` parameters is a compile error whenever the indices are dynamic. Accepting it with a runtime check `i != j` costs one compare and branch per call: it matches or beats the current workaround (copying one element out and back) and Rust's `get_disjoint_mut`. In the large-element case it is 1.8× faster than the workaround when the callee is not inlined (26.4 ms vs 48.3 ms, Rust 26.5 ms).
4. **Option (a), the per-call-site index check, beats option (b), dropping `noalias`.** Same speed or faster (accounts, not inlined: 62.1 ms vs 67.3 ms), no memory, and it keeps the language guarantee. With (b), `f(v[i], v[i])` silently runs with two aliased `var` parameters, which the language promises never happens. A Swift- or `RefCell`-style per-object flag is not needed in Clust, because every reference has a static origin. It would cost 8 bytes per object and was the slowest variant measured (77.1 ms vs 51.3 ms; Rust `RefCell` 85.1 ms).
5. **Recommendation:** do not adopt the single-active-reference rule for reads. Keep the current COLI rule (shared reads coexist, writes are exclusive), and adopt only the case-2 part: accept dynamically indexed sibling places in one call with a runtime `i != j` check, elided when the indices are provably different. Details below.

## The rule

### Definitions used by the experiment

- A **reference** is a borrow that the compiler tracks as a loan: a read-only or `var` parameter of class type, a `var` value parameter, a read-only alias of a class object (`let alias = object;`), a borrowed result, a borrow stored in an aggregate or a closure environment. Read-only value parameters are copies and are not references.
- A reference is **active** from the point where it is created to its last use. Liveness is the same flow-sensitive liveness COLI already uses: a later use anywhere on a path keeps it active, including a use in another loop iteration.
- While a reference is active, every **other** path to any overlapping place is **frozen**: reading or writing through it is an error. A reborrow derived from the active reference is not "other"; the active reference is frozen while its reborrow is active and becomes usable again when the reborrow ends.
- **Read-only vs `var`:** the rule does not distinguish them. This is the only change from COLI, where a read-only reference freezes writers only, and readers coexist.
- **Calls:** each argument reference is active for the whole call. Two arguments that overlap are an error (case 1), so `f(a, a)` and `f(a, a.field)` are rejected even when both parameters are read-only. The callee sees each parameter as the only active path to its target.
- **Returns:** a borrowed result is active from the call to its last use and freezes its origin, as today.
- **Assignment targets** are captured before the right-hand side is evaluated (two-phase): `p.x = p.x + 1` stays legal.
- **Loops:** a reference used in a later iteration stays active across the back edge.
- **Closures and suspension (case 3):** a reference stored in a closure environment or held across `await`/`yield_now` is a live loan until its last use, so it freezes its origin for that whole time. The checker needs no new code for this; the existing liveness already covers it.
- **Tasks:** data that one task can use is the data the rule covers; references cannot cross tasks.
- **Exemptions (case 4):** loans of `Cell<T>` classes and of weak targets keep shared reads. `core.cell` is not implemented yet, so the `Cell<T>` exemption is untested.
- **Dynamic indices (case 2):** two places that differ only by an index the compiler cannot evaluate (`v[i]`, `v[j]`) either stay a compile error (`strict`), are accepted with a runtime check that traps when the indices are equal (`check`), or are accepted without a check while the callee loses `noalias` (`nocheck`).

### Difference from the current rules

| Situation | Current COLI | Single active reference |
| --- | --- | --- |
| `let r = c; let s = c; r.v + s.v + c.v` | Accepted | Rejected |
| `f(c, c)`, both parameters read-only | Accepted; both `noalias readonly` | Rejected |
| `f(c, c)`, one `var` | Rejected | Rejected |
| `var r = c; r.v += 1; let x = c.v; r.v += 1;` | Rejected | Rejected |
| Closure reads `c`, then `c.v` is read, then the closure runs | Accepted | Rejected |
| A read-only alias held across `yield_now()`, owner read after it | Accepted | Rejected |
| `f(v[i], v[j])`, two `var` parameters | Rejected | `strict`: rejected; `check`: runtime check; `nocheck`: accepted |
| `p.x = p.x + i` through `var p` | Accepted | Accepted |

## Experimental implementation

All changes are on the research branch.

| File | Change |
| --- | --- |
| `compiler/core/src/mir/exclusivity.rs` | New. Reads `CLUST_EXCLUSIVITY` (`strict`, `check`, `nocheck`), the exemption test, `index_pair`, the `check` pass that inserts runtime checks, and the `nocheck` analysis of callees that lose `noalias`. |
| `compiler/core/src/mir/borrow_check/conflicts.rs` | The conflict test treats every loan as exclusive in the experimental modes, except exempt types. In `check` and `nocheck`, a conflict whose overlapping places differ only by dynamic indices is recorded instead of reported. `CLUST_EXCLUSIVITY_TRACE` prints each conflict with its MIR. |
| `compiler/core/src/llvm.rs`, `rust/program.rs`, `mir/interpret.rs` | Run the `check` pass before `copy_in_out`; LLVM omits `noalias` on the parameters of `nocheck` callees. |

The rule is enforced where COLI already decides conflicts, in the MIR loan check that the source checker calls (`coli::validate`). The HIR reference interpreter (`clust eval`) does not run the check pass, so it does not trap.

### Runtime check design

- **Where:** at the MIR block that accesses a place while a loan of a sibling element is live, which for calls is the evaluation of the second argument. The pass inserts `t = i != j; assert(t)` with the block's unwind edge, so a violation is an ordinary Clust panic with the source position of the argument. Both native backends trap with exit code 101.
- **Cost:** one compare and one well-predicted branch per access site, and no memory. The index values are already in registers.
- **Elision:** none is needed when the indices are constants (`v[0]`, `v[1]` are proven disjoint statically, as today). A real implementation would also skip the check when a range or equality fact proves `i != j`, for example `j = i + 1` with no wrap.
- **Not covered:** references returned by container methods. `Vec<T>.at_mut(i)` has the whole `self` as its origin, so two results conflict statically. A result contract that carries the index would let the same check apply. Today such results also cannot be passed to `var` parameters, because they are temporaries.
- **Per-object flags (Swift, `RefCell`)** are needed only when the compiler cannot name the origin of a reference. In Clust every class object has one owner and every reference has a static origin, so the index check is sufficient. The flag variant was measured only to compare costs (`accounts_flag.cl`, which sets and clears a `busy` field the way the compiler would).

## Corpus breakage

`clust check` on every program in `examples/`, `docs/target-examples/` (including `bench/`) and `stdlib/`: 100 files. Four files fail under the current rule as well (`clust_async.cl` needs the async prelude; `stdlib/fs.cl`, `net.cl` and `string.cl` are not standalone applications) and are excluded.

| Mode | Pass | Newly rejected |
| --- | ---: | ---: |
| Current | 96 | — |
| `strict` | 84 | 12 (6 examples, each also in `docs/target-examples`) |
| `check`, `nocheck` | 84 | 12, the same files |

Newly rejected examples: `borrowed_callables`, `borrowed_classes`, `borrowed_storage`, `borrowed_storage_write`, `clust_weak_identity`, `storage_modes`. Representative cases:

| Example | Pattern the rule rejects |
| --- | --- |
| `borrowed_classes` | `let alias = item; let holder = Holder.new(alias); let result = holder.get(); return item.value + result.value;` |
| `borrowed_callables` | `let result = apply(function, item); return item.value + result.value;` (the result is a read-only alias of `item`) |
| `borrowed_storage_write` | `let second_alias = second; ... set(holder, second_alias); return old_value + holder.value.value;` |
| `clust_weak_identity` | `let base: Animal = cat; assert(same_identity(base, cat));`: comparing identities needs two references to one object |
| `storage_modes` | `let alias = next; holder.value = alias; ... let array = {third, holder.value};` |

`cargo test --workspace --locked --no-fail-fast` with the variable set: 351 passed, **19 failed**, 1 ignored, against 370 passed on the base commit. The failing tests are identical in `strict` and `check`. All 19 fail because a test program is now rejected with `E0381` "access conflicts with a borrow that is used later". Examples: `nmm::n01_n02_aliases_and_sequential_reborrows` (`let b = a; let c = b; inspect(b) + inspect(c)`), `mir_verify::rejects_call_abi_and_storage_effect_tampering`, the borrowed-storage and borrowed-result suites, and the CLI tests that run every published example.

**Runtime traps:** none. No program in the corpus or the test suite has a dynamic-index overlap, so `check` inserts no checks and its IR equals the current IR.

## Measurements

Apple M3 Pro, macOS 26.6.2, Apple clang 21.0.0, rustc 1.100.0. Medians of 7 alternating runs after one warmup. Clust programs are built from `clust emit-llvm --overflow-checks=off` with clang; "not inlined" marks every Clust function `noinline`, and the Rust side uses `#[inline(never)]` on the helper. Peak RSS comes from `/usr/bin/time -l`. Build time includes the Clust front end. IR counts are for the hottest function after optimization; "noalias" counts function definitions with a `noalias` parameter in the module.

Programs (the checksum, the exit code, matches in every row):

- `rows`: 64 rows of `{i64; 64}` (512 bytes), `mix(var a, var b)` on rows `i` and `j`, 2,000,000 calls.
- `pairs`: `{i64; 64}`, `bump(var a: i64, var b: i64)` on elements `i` and `j` (copy-in/copy-out path), 50,000,000 calls.
- `accounts`: 64 heap-allocated `Account` objects in an array, `move_funds(var a, var b, amount)`, 50,000,000 calls.
- `tasks`: four spawned tasks, each running `rows` with 500,000 calls.

Clust variants: `copy`/`index` is what the current compiler accepts (copy one element out and back, or pass the array and two indices); `direct.check` passes both elements under the rule with the runtime check; `direct.nocheck` passes them without a check and without `noalias`; `flag` adds a per-object access flag. Rust variants: `split` uses `get_disjoint_mut` (a runtime check), `copy`/`index` mirror the Clust workaround, `unchecked` uses raw pointers, `refcell` is `Vec<Box<RefCell<Account>>>`.

### Release (-O3), inlined

| Benchmark | Current workaround | Rule + check | Rule, no `noalias` | Per-object flag | Rust |
| --- | ---: | ---: | ---: | ---: | ---: |
| `rows` | 25.7 ms | 26.3 ms | 24.5 ms | — | 26.5 ms (`split`), 25.9 ms (`copy`), 26.6 ms (`unchecked`) |
| `pairs` | 53.5 ms | 49.7 ms | 53.4 ms | — | 47.1 ms (`split`), 55.0 ms (`copy`) |
| `accounts` | 54.3 ms | 51.3 ms | 54.0 ms | 77.1 ms | 56.8 ms (`split`), 65.5 ms (`index`), 85.1 ms (`refcell`) |

### Release (-O3), callee not inlined

| Benchmark | Current workaround | Rule + check | Rule, no `noalias` | Per-object flag | Rust |
| --- | ---: | ---: | ---: | ---: | ---: |
| `rows` | 48.3 ms | **26.4 ms** | 26.4 ms | — | 26.5 ms (`split`), 48.6 ms (`copy`) |
| `pairs` | 55.0 ms | 49.5 ms | 55.4 ms | — | 50.3 ms (`split`), 56.7 ms (`copy`) |
| `accounts` | 58.6 ms | 62.1 ms | 67.3 ms | 103.0 ms | 60.3 ms (`split`), 67.4 ms (`index`), 82.3 ms (`refcell`) |

### Debug (-O0)

| Benchmark | Current workaround | Rule + check | Rule, no `noalias` | Per-object flag | Rust |
| --- | ---: | ---: | ---: | ---: | ---: |
| `rows` | 2290.9 ms | 2079.4 ms | 2060.5 ms | — | 819.8 ms (`split`), 825.4 ms (`copy`) |
| `pairs` | 1724.7 ms | 1320.5 ms | 1337.0 ms | — | 2162.8 ms (`split`), 323.7 ms (`copy`) |
| `accounts` | 1966.3 ms | 1721.3 ms | 1646.6 ms | 2168.7 ms | 2369.0 ms (`split`), 1039.0 ms (`index`), 1113.0 ms (`refcell`) |

At -O0 Clust is 2–5× slower than Rust in most rows because its unoptimized IR keeps every MIR temporary in memory; that is a separate issue. Between the Clust variants, the check costs nothing measurable at -O0.

### Tasks (Rust fallback, four tasks)

| Program | Median | Peak RSS | Binary | Build |
| --- | ---: | ---: | ---: | ---: |
| `tasks_copy`, current | 42.9 ms | 1680 KiB | 849,152 B | 6.35 s |
| `tasks_direct`, check | 46.8 ms | 1696 KiB | 849,152 B | 4.15 s |
| `tasks_direct`, nocheck | 46.3 ms | 1680 KiB | 849,152 B | 4.21 s |
| Rust, four threads, `get_disjoint_mut` | 14.9 ms | 1744 KiB | 517,296 B | 0.21 s |

The check is thread-local (it compares two indices) and needs no atomics, so tasks change nothing about its cost. The tasks run on the scheduler thread because a function with array locals is not movable to a worker; that, not the rule, is the gap to Rust threads.

### Memory, size and compile time

- **Peak RSS** is 1.3–1.4 MiB for every Clust variant and 1.5 MiB for Rust; the rule and the check change nothing measurable.
- **Per-object flag:** one `bool` per object, padded to 8 bytes: `Account` grows from 16 to 24 bytes (+50%). Rust's `RefCell` adds a word per object as well. The index check adds no data.
- **Allocations:** none of the modes changes allocation counts (`accounts`: 64 object allocations in Clust, 64 boxes plus one vector in Rust).
- **Binary size:** a program with at least one runtime check links the panic-reporting path, which raises the stripped-down executables from 16–33 KB to about 50 KB. Programs that already contain any assertion pay nothing extra.
- **Compile time:** `check` and `nocheck` run the loan analysis a second time in the backend. For `rows` and `pairs` the build time is the same in every mode (0.61 s and 0.11 s). For `accounts` the `check` build took 1.0 s against 0.46 s for `nocheck` and the current workaround; the cause was not investigated. A real implementation would record the checks during the first analysis instead of repeating it.

### IR evidence

- With the check, the not-inlined `mix` keeps `noalias` on both rows and vectorizes (66 vector operations, 67 loads, 36 stores, the same as Rust `split`). The current workaround's extra 512-byte copies show up as 131 loads and 100 stores in the caller.
- `nocheck` removes `noalias` from `mix` and `move_funds` (one and two fewer `noalias` definitions). `mix` still vectorizes, because LLVM versions the loop with its own overlap check. `move_funds` cannot, so it reloads after each store: 67.3 ms vs 62.1 ms with the check.
- Read-only exclusivity adds no attribute LLVM can use: the signatures of the 78 corpus programs, and of `add(a: C, b: C, var o: C)`, are the same with and without the rule.

## Recommendation

**Do not adopt the rule for reads.** It rejects common, safe programs (aliases that only read, identity comparison, read-only holders) and gives the optimizer nothing it does not already have, because `noalias` only depends on writes being exclusive. The current COLI rule already provides exactly the guarantee LLVM needs.

**Adopt case 2 with option (a): accept dynamically indexed sibling places with a runtime check.** It turns a compile error into working code, costs one compare per call, matches Rust's `get_disjoint_mut`, keeps `noalias`, and needs no memory. Option (b) is never faster, loses `noalias` for every caller of the affected callee, and silently breaks the exclusivity promise when the indices are equal.

Case 1 (overlapping arguments are an error) and case 3 (closures and suspension keep a reference active) are already the current behavior for every combination that involves a write, so nothing changes there. Case 4 (`Cell<T>`, weak) remains the exemption it is today.

To implement option (a) for real:

1. Move the index-pair recognition from the research flag into COLI proper: a conflict whose overlapping places differ only by dynamic indices becomes a checked access instead of an error, for `var` arguments and for reads of a sibling element while a `var` borrow is live.
2. Record the checks in MIR (a dedicated `CheckDisjoint` terminator would be clearer than the current `assert` pair) so all backends and the HIR interpreter trap the same way, with a diagnostic naming both indices.
3. Elide checks with constant indices and with simple range facts; report remaining checks in compiler diagnostics.
4. Give container methods an index-carrying result contract so `v.at_mut(i)` and `v.at_mut(j)` can use the same check.
5. Tests: equal indices trap in both native backends and both interpreters; unequal indices run; constant distinct indices insert no check; the IR keeps `noalias`.

## Reproduction

```sh
git switch research/single-active-reference
cargo build --release --locked -p clust -p clust-runtime
cd performance/single-active-reference
python3 generate.py
python3 measure.py /tmp/single-active-reference 7
python3 measure_async.py /tmp/single-active-reference-async 7
CLUST_EXCLUSIVITY=strict cargo test --workspace --locked --no-fail-fast
```
