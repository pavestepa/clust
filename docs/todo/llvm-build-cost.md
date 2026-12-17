# Separate LLVM optimization and linking costs

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

External tool startup, textual IR transfer, LLVM passes or linking may dominate small builds even after compiler analysis improves.

## Experiment

Time [tool execution](../../compiler/src/driver/native_tools.cl) separately for IR, object, archive and linked executable production. Record matched clean and edited builds and a repeated identical IR control. Compare debug and release flags separately. Treat an embedded LLVM prototype as a later experiment under the [toolchain decision](../native-compiler-checkpoints.md#toolchain-dependency). Revisit debug stepping when debug information is available.

## Decision

Report wall time and process memory at each boundary with the same tool versions and target. Require identical diagnostics and executable behavior. Preserve the current Clang route unless a measured gain justifies the integration cost.
