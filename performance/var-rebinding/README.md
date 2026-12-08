# var-rebinding

Micro-benchmarks for the [`var` rebinding research](../../docs/research/var-rebinding.md). They compare read-only, promoted, shadowed and write-back `var` parameters, class alias rebinding and task mobility, each with a hand-written Rust equivalent.

| File | Purpose |
| --- | --- |
| `generate.py` | Writes every `.cl` and `.rs` program in this directory. |
| `measure.py` | Builds each program at `-O3` with overflow checks off and times alternating runs. |
| `ir_variants.py` | Rewrites the emitted LLVM IR to model `noinline` callees and `noalias` parameters, then counts IR operations and times each variant. |
| `mobility_probe.rs` | Prints which functions `movable_tasks` accepts for each parameter form. |
| `async/` | Tasks that call a sync loop function with a promoted, shadowed or write-back parameter. |

Programs are grouped by the prefix before the first underscore: `array`, `axpy`, `class`, `promote` and `scalar`. Each Clust program and its Rust counterpart exit with the same checksum modulo 251.

```sh
cargo build --release --locked -p clust -p clust-runtime
python3 generate.py
python3 measure.py /tmp/var-rebinding 11
python3 ir_variants.py /tmp/var-rebinding-ir 11
```

`ONLY=<prefix>` limits `ir_variants.py` to one group. The results are recorded in the research document.
