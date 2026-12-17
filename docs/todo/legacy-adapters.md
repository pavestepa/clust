# Retire historical adapters after conformance

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work and acceptance

Inventory consumers of the opt-in mixed-language runner and [historical Tokio support](../../runtime/src/tokio_support.rs). Follow the [removal gates](../stdlib-migration.md#runtime-and-foreign-boundaries). Require [public-library conformance](stdlib-conformance.md) before removing the importer and native coverage for structured tasks, channels, synchronization and actor behavior before retiring the compatibility runtime. Retain the benchmark records and verify the standard build, Rust bootstrap and explicit Rust compiler option independently.
