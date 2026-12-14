# Clust language server

The server follows the active Clust compiler. The [language transition](../docs/language-transition.md) governs new language, std and runtime work.

This project owns the Rust stdio server, its VS Code client and native extension packaging. It is a Cargo workspace member. Install the server alone with `cargo install --path lsp --locked` from the repository root. [VS Code installation and packaging](vscode/README.md)

Opening or editing a document schedules background project analysis. The server reads open buffers before disk files and uses the compiler's manifest resolver, module loader, type checker and ownership checks. It publishes source ranges in UTF-16 and includes compiler notes as related locations. Changes arriving during analysis supersede its diagnostics. The VS Code client also watches Clust sources and manifests.

Hover, completion, argument help, definition and references use a source index that can operate on incomplete code. The last matching compiler snapshot supplies local types and concrete generic arguments. The source index resolves simple aliases, inherited and extended members, direct chains and single-parameter generic receivers. Ambiguous imports, multiple generic parameters, complex closures and incomplete chains may have limited navigation. Completion includes shared operations, nested callback fields, string and array members. Copy availability is checked by the compiler.

Full semantic tokens classify declarations and references using UTF-16 offsets. Clients supporting refresh receive updated hints and tokens when background analysis finishes. Hover includes checked array representations and native shared synchronization. Set the initialization option `showColiHints` to true for inline facts. Fixed length does not imply stack allocation. Rename checks the proposed synchronous project with the compiler and returns versioned edits. Names with conflicts or an invalid resulting project are rejected.

Inlay hints expose inferred local types and ownership modes for checked calls. Enable inlay hints in the editor to see them. Quick fixes insert missing semicolons and suggest imports from reachable project modules. Formatting adjusts block indentation using the editor's indentation settings.

Async files use the same Clust parser, checker, ownership and effect analysis as synchronous files. The server recognizes colon result effects, typed callables, raw pointers and owner promotion. It does not invoke Tokio or Cargo to check an async document. Direct Rust source integration and await syntax are rejected.

## Development

```sh
cargo build --locked -p clust-lsp
npm ci --prefix lsp/vscode
node lsp/vscode/test/server.js target/debug/clust-lsp
```

The integration test starts a real client and server, changes an imported module in memory, checks navigation and edits, and sends an invalid native async function through the ordinary checker.
