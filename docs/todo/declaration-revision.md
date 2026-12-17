# Align declaration syntax across the toolchain

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Compare [declaration rules](../semantics/declarations.md) with both parsers, semantic checking, formatting, LSP support and published examples. Preserve existing `extend` and enum forms. Check alias expansion and cycles, class and struct rules, method prefixes and array literal inference. Separate already accepted forms from missing coverage. Treat construction and payload access for bodyless struct wrappers as open decisions.

## Acceptance

Run the [declaration acceptance cases](../semantics/declarations.md#acceptance-checks) in the CLI and editor. Test invalid forms, source locations, inference through generics and matching native behavior. Record unresolved wrapper decisions before adding syntax.
