# Type checking and HIR

[entries.cl](entries.cl) collects function signatures. [bodies.cl](bodies.cl) checks expressions and runs feedback when parameter or return contracts change. [specialize.cl](specialize.cl) manages generic instantiations using the types in [nominals.cl](nominals.cl). [hir.cl](hir.cl) represents checked nodes. Closures, captures, patterns, calls and numeric conversions must retain the source span for later diagnostics.

[All compiler phases](../README.md)
