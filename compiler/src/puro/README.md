# PURO optimization

[puro.cl](puro.cl) plans from verified graphs. [puro_demand.cl](puro_demand.cl) traces consumers and [puro_search.cl](puro_search.cl) selects candidates within a budget. Separate rules cover checked ranges, reductions, bytes, tuples, field access across calls, streaming, arenas and frame reuse. [puro_proof.cl](puro_proof.cl) checks supported symbolic rewrites. The compiler builds no P14 selector into this path.

[puro_trials.cl](puro_trials.cl) recognizes bounded sums, plans initial byte
capacity, emits guarded vector reductions and checks scoped temporary arrays.
[puro_packed.cl](puro_packed.cl) proves a complete little-endian field layout.
Native PURO selects T1–T4 by default on eligible inputs. The vector
reduction uses T1's checked guard. T4 requires little-endian ARM64.
T5 stack storage remains opt-in and uses the existing region validator.
See the [requirements and decisions](../../../docs/native-compiler-checkpoints.md#five-compiler-transformations)
and [selection and replay controls](../../../docs/cli.md#puro).

[All compiler phases](../README.md)
