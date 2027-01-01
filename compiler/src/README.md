# Compiler source map

The [application entry](driver/driver.cl) exports `clust_frontend`. For a normal build, follow the phases below in order. The probes have separate entry points and are excluded from the application driver.

| Directory | Responsibility | Start here |
| --- | --- | --- |
| [driver](driver/README.md) | Commands, files, manifests and external tools | [driver.cl](driver/driver.cl) |
| [syntax](syntax/README.md) | Tokens, spans, grammar and diagnostics | [lexer.cl](syntax/lexer.cl) |
| [modules](modules/README.md) | Source discovery, names, visibility and trusted library inputs | [loader.cl](modules/loader.cl) |
| [declarations](declarations/README.md) | Inheritance, interfaces, dispatch and declaration preparation | [preparation.cl](declarations/preparation.cl) |
| [check](check/README.md) | Type checking, specialization and typed HIR | [bodies.cl](check/bodies.cl) |
| [mir](mir/README.md) | Control flow, calls, liveness and initialization | [flow.cl](mir/flow.cl) |
| [coli](coli/README.md) | Inferred contracts, ownership and graph verification | [validation.cl](coli/validation.cl) |
| [semantic](semantic/semantic.cl) | A8.4 discovery before COLI, proof checks against current MIR and schedule selection | [Design](../../docs/semantic-planning.md) |
| [puro](puro/README.md) | Demand analysis, candidate selection and proofs | [puro.cl](puro/puro.cl) |
| [llvm](llvm/README.md) | Physical graphs, ABI, LLVM text and cleanup | [ir_emit.cl](llvm/ir_emit.cl) |
| [probes](probes/README.md) | Standalone phase and verification tests | [validation_test.cl](probes/validation_test.cl) |

## Editing a module

Each filename identifies one module across all directories. Keep basenames unique. The [package builder](../bundle.py) rejects collisions and stages the files unchanged for the existing `mod name` and `crate.name` references. A new module also needs a declaration in each entry point that uses it. Edit these sources directly. Restage before a manual [self-build](../README.md#rebuild-the-compiler-with-clust).

After changing the standard library or compiler intrinsics, run `python3 compiler/bundle.py` from the repository root and review [bundle.cl](modules/bundle.cl). The normal build checks that it is up to date.
