# Control flow and MIR

[flow.cl](flow.cl) lowers HIR to functions with locals, basic blocks, normal successors and unwind edges. [reachability.cl](reachability.cl) prunes unreachable paths. [calls.cl](calls.cl) tracks interprocedural dependencies. Structural validation, liveness, definite initialization and exit checks run on these graphs and guard later physical lowering.

[All compiler phases](../README.md)
