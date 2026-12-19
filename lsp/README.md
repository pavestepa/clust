# Clust language server

[server.cl](src/server.cl) owns the JSON-RPC session, initialization, document notifications, diagnostic publication, refresh requests and all editor response builders. [framing.cl](src/framing.cl) parses the input headers and writes byte-counted output headers. The server supports full document synchronization over stdio. Input headers are limited to 8 KiB and each input body to 64 MiB.

## Native integration

[build.rs](build.rs) compiles the Clust entry points to LLVM IR with the workspace bootstrap compiler. Clang and ar produce a static library linked into one executable. The VS Code client starts that executable directly.

The server still depends on Rust. [main.rs](src/main.rs) owns the background worker and versioned buffers. [io_adapter.rs](src/io_adapter.rs) provides byte I/O and JSON serialization. [json_adapter.rs](src/json_adapter.rs) exposes event-local JSON handles. Zero means null. Fields and array entries are copied, so a response can release temporary handles after each row.

[queries.rs](src/queries.rs) connects Clust to the Rust compiler checker, lexer and source index. The index handles incomplete code. Checked snapshots supply inferred types and mutable arguments. The compiler verifies a proposed rename before the server offers versioned edits. Stale analysis results are discarded.

## Editor behavior

Open buffers take priority over disk files. The nearest Clust.toml selects the project entry, with main.cl as a fallback. Module paths distinguish name.cl and name/mod.cl and support explicit, grouped, aliased and wildcard imports. F12 on a module opens its file. Ambiguous wildcard imports, re-exports, complex generic chains and incomplete expressions may limit navigation.

The server reports UTF-16 positions. Hints show inferred source types and a var prefix on mutable call arguments. Hover shows source signatures. Compiler errors remain visible, including errors about temporary arguments. The [VS Code extension](vscode/README.md) also watches sources and manifests, with TextMate highlighting while semantic tokens are unavailable.

## Build and test

Use the [compiler prerequisites](../compiler/README.md) and Node.js 22 or newer. From the repository root run

```sh
cargo build --locked -p clust-lsp
cargo test --locked -p clust-lsp
npm ci --prefix lsp/vscode
node lsp/vscode/test/grammar.js
node lsp/vscode/test/framing.js target/debug/clust-lsp
node lsp/vscode/test/server.js target/debug/clust-lsp
npm run package --prefix lsp/vscode
```

Install the standalone server with `cargo install --path lsp --locked`. The extension packages its own platform-specific server.
