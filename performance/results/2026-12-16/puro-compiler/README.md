# C2 lexer on macOS ARM64

Run `python3 -B performance/puro-compiler/measure.py` after the C2 checks.
[Raw measurements](lexer.json) contain 12 rotated paired rounds after warmup.
Every timed run also compared the complete emitted records outside the lexer interval.
The final column gives the median paired PURO / Rust release time ratio with
a 95% bootstrap interval (5,000 resamples). Times are median milliseconds.

| Input | Clust off | PURO | Rust release | Rust checked | Ratio |
| --- | ---: | ---: | ---: | ---: | ---: |
| Lexer source ×12 | 2.590 | 1.895 | 3.115 | 3.136 | 0.611 [0.601, 0.630] |
| Todo source ×12 | 0.868 | 0.602 | 1.038 | 1.073 | 0.579 [0.557, 0.591] |
| Malformed snippet ×1800 | 0.848 | 0.545 | 1.107 | 1.207 | 0.481 [0.460, 0.506] |

| Input | PURO process ms | Rust release process ms | PURO peak MiB | Rust release peak MiB |
| --- | ---: | ---: | ---: | ---: |
| Lexer | 38.96 | 13.30 | 9.97 | 6.80 |
| Todo | 14.56 | 6.63 | 3.77 | 3.55 |
| Malformed | 38.05 | 10.41 | 5.05 | 6.94 |

Darwin wait4 peak RSS covers the entire process including decoding, output
and cleanup. The adapters differ in buffering (Clust putchar and Rust Vec).
The process comparison includes that difference. Two inputs exceed the
Rust memory target and all three exceed Rust wall time. These data cannot
isolate lexer memory or predict full compiler performance. All rounds ran
on a single machine with the same inputs.
