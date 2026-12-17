# Module resolution

[loader.cl](loader.cl) resolves external and inline modules under the package root. [linker.cl](linker.cl) builds a symbol table and checks visibility. [rewrite.cl](rewrite.cl) resolves references before checking declarations. [trusted.cl](trusted.cl) limits compiler capabilities to the bundled library. Regenerate [bundle.cl](bundle.cl) from the repository root with `python3 compiler/bundle.py`.

[All compiler phases](../README.md)
