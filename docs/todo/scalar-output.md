# Complete native scalar formatting

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

The mixed [print regression](../../cli/tests/commands/scalar_output_and_assertions.rs) reaches `unsupported scalar output type` for a floating-point value. Define the expected formatting using existing observable output and extend [scalar emission](../../compiler/src/llvm/ir_output.cl). Include both floating-point widths, signed zero, finite extremes and non-finite values supported by the language.

## Acceptance

Check the fixture emits `value=7`, `true`, `x` and `1.5` on separate lines, including the final newline. Compare byte sequences in debug and release with and without PURO. Keep partial output and destructor order on a later fault.
