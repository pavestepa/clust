# Declarations and dispatch

[preparation.cl](preparation.cl) prepares declarations for checking. [polymorphism.cl](polymorphism.cl) and [dispatch.cl](dispatch.cl) handle inherited and interface calls. The remaining passes resolve defaults, base construction, type instantiation and forwarded signatures. [adapters.cl](adapters.cl) retains the foreign symbol contracts needed by LLVM.

[All compiler phases](../README.md)
