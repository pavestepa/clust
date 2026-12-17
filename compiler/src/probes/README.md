# Compiler probes

[main.cl](main.cl) implements the framed differential test driver. [validation_test.cl](validation_test.cl) exercises the verifier. The cursor, graph and semantic probes isolate individual phases. These files are test inputs, separate from the application CLI entry. The [experiment directory](../../../performance/puro-compiler/) retains the comparison scripts and fixtures.

[All compiler phases](../README.md)
