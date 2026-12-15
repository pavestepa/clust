# Clust for VS Code

Version 0.2.0 bundles the current compiler checker. See the [language transition](https://github.com/pavestepa/clust/blob/main/docs/language-transition.md) for current language changes.

Install the VSIX built for your operating system and architecture through **Extensions: Install from VSIX...** in the command palette. Open a Clust project folder and a `.cl` file. The extension starts its bundled language server. If another extension claims the same suffix, select **Clust** in the language mode picker.

Use F12 for a definition, Shift+F12 for references, F2 for rename, and **Trigger Suggest** for completions. Enable **Editor: Inlay Hints** to see available type and ownership information. Native async type checking uses the bundled server and does not require Tokio.

## Editor support

Semantic highlighting follows declarations and references. Incomplete documents still have TextMate highlighting and source-based completion. Use a dot after an array, string or shared value to inspect members. Type and ownership hints use the checked document version.

Hover over a checked array or shared binding to inspect its representation. Enable `clust.showColiHints` and reload the window to include these facts in inlay hints. Set `editor.inlayHints.enabled` to `on` if hints are hidden. The editor reports fixed or growable storage and native synchronization choices where known. Final placement in registers, the stack or heap is not inferred by the extension.

## Build a package on the target machine

Run from the repository root with Rust, Cargo and Node.js 22 or newer:

```sh
npm ci --prefix lsp/vscode
npm run package --prefix lsp/vscode
```

The resulting platform-specific VSIX in this directory contains the optimized Rust binary, client dependencies and syntax grammar. Set `clust.serverPath` in User Settings to test a different server binary. For extension development, launch `code --extensionDevelopmentPath="$PWD/lsp/vscode" .` from the repository root. On macOS the launcher is also available at `/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code`.
