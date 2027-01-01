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

[puro_snapshots.cl](puro_snapshots.cl) implements the opt-in M14 pass on
the physical MIR after COLI. It preserves the application API and original
loader, emitting a private loader variant for a proven overwritten byte
field. The proof requires a complete copy setter, a resolved mutable model
parameter, a straight-line path to its overwrite, and no observation or
user cleanup of the omitted value. Bounds and address checks remain in
the variant. Unknown calls, returned aliases, branches and unresolved
reborrow chains reject the candidate. A module budget limits the pass to
4096 candidate sites, 16 variants and 2048 cloned MIR blocks.

[puro_roundtrip.cl](puro_roundtrip.cl) adds M15 at model level 15. It
matches a load and writeback between two distinct mutable parameters.
Both methods must select the same vector field and row using the same
model key, optionally minus a matching constant. One complete byte setter
must copy the same field in opposite directions. A single-entry path may
change scalar siblings through proven setters. A key change, byte write,
unknown call, branch or join invalidates the proof. Only that writeback
uses the private variant, within the shared M14 budget. It skips the
setter for nonempty rows with exact capacity. The original setter handles
spare capacity, empty arrays and scoped storage so that the observable
capacity and cleanup of `copy()` are preserved.
