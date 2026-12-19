# Clust for VS Code

Version 0.3.0 bundles the Clust language server. See the [language transition](https://github.com/pavestepa/clust/blob/main/docs/language-transition.md) for current language changes.

Install the VSIX built for your operating system and architecture through **Extensions: Install from VSIX...** in the command palette. Open a Clust project folder and a `.cl` file. The extension starts its bundled language server. If another extension claims the same suffix, select **Clust** in the language mode picker.

Use F12 for a definition, Shift+F12 for references, F2 for rename, and **Trigger Suggest** for completions. Enable **Editor: Inlay Hints** to see inferred types and mutable arguments. Native async type checking uses the bundled server and does not require Tokio.

## Editor support

The grammar uses TypeScript theme scopes. All public declarations and fields share the same `pub` modifier. Exact colors depend on the active theme. Dot completion covers arrays, strings, shared values and imported modules.

Enable `editor.inlayHints.enabled` to see inferred types and `var` before arguments passed to mutable parameters. These hints do not change the source. Hover shows signatures without storage, borrowing or synchronization details.

## Build a package on the target machine

Run from the repository root with Rust, Cargo, Python 3, Clang, ar and Node.js 22 or newer.

```sh
npm ci --prefix lsp/vscode
npm run package --prefix lsp/vscode
```

The resulting platform-specific VSIX in this directory contains the optimized native server, client dependencies and syntax grammar. Set `clust.serverPath` in User Settings to test a different server binary. For extension development, launch `code --extensionDevelopmentPath="$PWD/lsp/vscode" .` from the repository root. On macOS the launcher is also available at `/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code`.
