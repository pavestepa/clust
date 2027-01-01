mod framing;
use crate.framing.send;

// JSON handles belong to one event. Zero represents null. Only scalar session
// state survives lsp_receive(), so edits cannot keep old snapshots alive.
extern "C" {
    fn lsp_receive(revision: i64, delay: i32): i32;
    fn lsp_literal(data: Array<u8>): i32;
    fn lsp_field(value: i32, key: i32): i32;
    fn lsp_put(value: i32, key: i32, item: i32);
    fn lsp_equal(left: i32, right: i32): i32;
    fn lsp_parse(value: i32): i32;
    fn lsp_number(value: i64): i32;
    fn lsp_concat(a: i32, b: i32): i32;
    fn lsp_repeat(s: i32, count: i32): i32;
    fn lsp_int(value: i32): i32;
    fn lsp_size(value: i32): i32;
    // put and push copy their inputs. Reclaim temporary handles after each row.
    fn lsp_mark(): i32;
    fn lsp_release(mark: i32);
    fn lsp_push(array: i32, value: i32);
    fn lsp_item(value: i32, index: i32): i32;
    fn lsp_update(uri: i32, version: i32, text: i32): i32;
    fn lsp_inspect(operation: i32, params: i32): i32;
}

fn text(s: string): i32 {
    var bytes: Array<u8> = [];
    bytes.reserve(s.len());
    var i: usize = 0;
    while i < s.len() { bytes.push(s.byte_at(i)); i += 1; }
    unsafe* { return lsp_literal(bytes); }
}
fn json(s: string): i32 { unsafe* { return lsp_parse(text(s)); } }
fn get(obj: i32, key: string): i32 { unsafe* { return lsp_field(obj, text(key)); } }
fn set(obj: i32, key: string, value: i32) { unsafe* { lsp_put(obj, text(key), value); } }
fn is(value: i32, expected: string): bool { unsafe* { return lsp_equal(value, text(expected)) != 0; } }
fn query(op: string, params: i32): i32 { unsafe* { return lsp_inspect(text(op), params); } }
fn packet(): i32 { return json("{\"jsonrpc\":\"2.0\"}"); }
fn error(code: i64, message: i32): i32 {
    let result = json("{}");
    unsafe* { set(result, "code", lsp_number(code)); }
    set(result, "message", message);
    return result;
}
fn supports(workspace: i32, feature: string): bool {
    unsafe* { return lsp_equal(get(get(workspace, feature), "refreshSupport"), json("true")) != 0; }
}
fn refresh(method: string, id: i64) {
    let request = packet();
    set(request, "method", text(method));
    unsafe* {
        set(request, "id", lsp_number(id));
        send(request);
    }
}
fn publish(batch: i32) {
    var i = 0;
    unsafe* {
        while i < lsp_size(batch) {
            let mark = lsp_mark();
            let notification = packet();
            set(notification, "method", text("textDocument/publishDiagnostics"));
            let row = lsp_item(batch, i);
            let params = json("{}");
            set(params, "uri", lsp_item(row, 0));
            let version = lsp_item(row, 1);
            if version != 0 { set(params, "version", version); }
            set(params, "diagnostics", lsp_item(row, 2));
            set(notification, "params", params);
            send(notification);
            lsp_release(mark);
            i += 1;
        }
    }
}
fn capabilities(): i32 {
    let result = json("{\"serverInfo\":{\"name\":\"clust-lsp\",\"version\":\"0.1.0\"},\"capabilities\":{}}");
    let caps = get(result, "capabilities");
    set(caps, "textDocumentSync", json("{\"openClose\":true,\"change\":1}"));
    set(caps, "semanticTokensProvider", json("{\"legend\":{\"tokenTypes\":[\"type\",\"class\",\"struct\",\"interface\",\"enum\",\"function\",\"method\",\"property\",\"variable\",\"parameter\",\"keyword\",\"decorator\",\"typeParameter\",\"modifier\",\"namespace\"],\"tokenModifiers\":[\"declaration\"]},\"full\":true}"));
    set(caps, "completionProvider", json("{\"triggerCharacters\":[\".\",\"[\"]}"));
    set(caps, "signatureHelpProvider", json("{\"triggerCharacters\":[\"(\",\",\"]}"));
    set(caps, "renameProvider", json("{\"prepareProvider\":true}"));
    let enabled = json("true");
    set(caps, "hoverProvider", enabled);
    set(caps, "definitionProvider", enabled);
    set(caps, "referencesProvider", enabled);
    set(caps, "documentFormattingProvider", enabled);
    set(caps, "inlayHintProvider", enabled);
    set(caps, "codeActionProvider", enabled);
    set(result, "capabilities", caps);
    return result;
}

// The index reports checked types and mutable argument positions. Keep
// implementation details out of both the label and the tooltip.
fn inlay_hints(params: i32): i32 {
    let facts = query("hints", params);
    if get(facts, "failure") != 0 { return facts; }
    let result = json("[]");
    let type_key = text("type");
    let position_key = text("position");
    let type_hint = text("{\"kind\":1}");
    let argument_hint = text("{\"kind\":2,\"label\":\"var\",\"paddingRight\":true}");
    var i = 0;
    unsafe* {
        while i < lsp_size(facts) {
            let mark = lsp_mark();
            let fact = lsp_item(facts, i);
            let ty = lsp_field(fact, type_key);
            var hint = 0;
            if ty == 0 { hint = lsp_parse(argument_hint); }
            else {
                hint = lsp_parse(type_hint);
                set(hint, "label", ty);
            }
            lsp_put(hint, position_key, lsp_field(fact, position_key));
            lsp_push(result, hint);
            lsp_release(mark);
            i += 1;
        }
    }
    return result;
}

// The source index emits absolute UTF-16 positions and symbol categories.
// The wire format uses deltas and indices into the advertised legend.
fn semantic_tokens(params: i32): i32 {
    let rows = query("tokens", params);
    if get(rows, "failure") != 0 { return rows; }
    let result = json("{}");
    let kinds = json("{\"type\":0,\"class\":1,\"struct\":2,\"interface\":3,\"enum\":4,\"function\":5,\"method\":6,\"field\":7,\"local\":8,\"parameter\":9,\"keyword\":10,\"derive\":11,\"modifier\":13,\"module\":14}");
    let data = json("[]");
    var line = 0;
    var column = 0;
    var i = 0;
    unsafe* {
        while i < lsp_size(rows) {
            let mark = lsp_mark();
            let row = lsp_item(rows, i);
            let next_line = lsp_int(lsp_item(row, 0));
            let next_column = lsp_int(lsp_item(row, 1));
            if next_line != line { column = 0; }
            lsp_push(data, lsp_number((next_line - line) as i64));
            lsp_push(data, lsp_number((next_column - column) as i64));
            lsp_push(data, lsp_item(row, 2));
            lsp_push(data, lsp_field(kinds, lsp_item(row, 3)));
            lsp_push(data, lsp_item(row, 4));
            line = next_line;
            column = next_column;
            lsp_release(mark);
            i += 1;
        }
    }
    set(result, "data", data);
    return result;
}

fn signature_help(params: i32): i32 {
    let call = query("signature", params);
    if call == 0 || get(call, "failure") != 0 { return call; }
    let result = json("{\"activeSignature\":0}");
    let signature = json("{}");
    set(signature, "label", get(call, "signature"));
    let names = get(call, "params");
    let arguments = json("[]");
    var i = 0;
    unsafe* {
        while i < lsp_size(names) {
            let mark = lsp_mark();
            let argument = json("{}");
            set(argument, "label", lsp_item(names, i));
            lsp_push(arguments, argument);
            lsp_release(mark);
            i += 1;
        }
    }
    set(signature, "parameters", arguments);
    let list = json("[]");
    unsafe* { lsp_push(list, signature); }
    set(result, "signatures", list);
    set(result, "activeParameter", get(call, "active"));
    return result;
}

fn quick_fixes(params: i32): i32 {
    let fixes = query("fixes", params);
    if get(fixes, "failure") != 0 { return fixes; }
    let uri = get(get(params, "textDocument"), "uri");
    let result = json("[]");
    var i = 0;
    unsafe* {
        while i < lsp_size(fixes) {
            let mark = lsp_mark();
            let fix = lsp_item(fixes, i);
            let action = json("{\"kind\":\"quickfix\"}");
            let changes = json("{}");
            let edits = json("[]");
            let diagnostics = json("[]");
            let edit = json("{}");
            let path = get(fix, "path");
            if path == 0 {
                set(action, "title", text("Insert missing semicolon"));
                set(edit, "newText", text(";"));
            } else {
                set(action, "title", lsp_concat(text("Import "), path));
                set(edit, "newText", lsp_concat(text("use "), lsp_concat(path, text(";\n"))));
            }
            set(edit, "range", get(fix, "range"));
            lsp_push(edits, edit);
            lsp_put(changes, uri, edits);
            let workspace = json("{}");
            set(workspace, "changes", changes);
            set(action, "edit", workspace);
            lsp_push(diagnostics, get(fix, "diagnostic"));
            set(action, "diagnostics", diagnostics);
            lsp_push(result, action);
            lsp_release(mark);
            i += 1;
        }
    }
    return result;
}

fn formatting(params: i32): i32 {
    let rows = query("indent", params);
    if get(rows, "failure") != 0 { return rows; }
    let options = get(params, "options");
    let result = json("[]");
    var depth = 0;
    var i = 0;
    unsafe* {
        var unit = text("\t");
        if lsp_equal(get(options, "insertSpaces"), json("false")) == 0 {
            var width = lsp_int(get(options, "tabSize"));
            if width <= 0 { width = 4; }
            if width > 16 { width = 16; }
            unit = lsp_repeat(text(" "), width);
        }
        while i < lsp_size(rows) {
            let mark = lsp_mark();
            let row = lsp_item(rows, i);
            let delta = lsp_int(get(row, "delta"));
            if delta < 0 && depth > 0 { depth -= 1; }
            let prefix = get(row, "prefix");
            if prefix != 0 {
                let indent = lsp_repeat(unit, depth);
                if lsp_equal(prefix, indent) == 0 {
                    let edit = json("{}");
                    set(edit, "range", get(row, "range"));
                    set(edit, "newText", indent);
                    lsp_push(result, edit);
                }
            }
            if delta > 0 { depth += 1; }
            lsp_release(mark);
            i += 1;
        }
    }
    return result;
}

fn completion(params: i32): i32 {
    let rows = query("candidates", params);
    if get(rows, "failure") != 0 { return rows; }
    let result = json("[]");
    var i = 0;
    unsafe* {
        while i < lsp_size(rows) {
            let mark = lsp_mark();
            let row = lsp_item(rows, i);
            let candidate = json("{}");
            set(candidate, "label", lsp_item(row, 0));
            set(candidate, "kind", lsp_item(row, 1));
            if lsp_size(row) > 2 { set(candidate, "detail", lsp_item(row, 2)); }
            if lsp_size(row) > 3 { set(candidate, "documentation", lsp_item(row, 3)); }
            lsp_push(result, candidate);
            lsp_release(mark);
            i += 1;
        }
    }
    return result;
}

fn location(uri: i32, span: i32): i32 {
    let result = json("{}");
    set(result, "uri", uri);
    set(result, "range", span);
    return result;
}

fn definition(params: i32): i32 {
    let row = query("location", params);
    if row == 0 || get(row, "failure") != 0 { return row; }
    unsafe* { return location(lsp_item(row, 0), lsp_item(row, 1)); }
}

fn can_rename(name: i32): bool {
    return name != 0 && !is(name, "main") && !is(name, "new") && !is(name, "drop");
}

// Source ranges are grouped by file. Only a rename needs versioned edits.
// The compiler adapter verifies the proposed project before exposing them.
fn occurrences(params: i32, rename: bool): i32 {
    var snapshot = 0;
    if rename { snapshot = query("edits", params); }
    else { snapshot = query("uses", params); }
    if snapshot == 0 || get(snapshot, "failure") != 0 { return snapshot; }
    if rename && !can_rename(get(snapshot, "name")) {
        return json("{\"failure\":\"Cannot rename a reserved declaration\"}");
    }
    let name = get(params, "newName");
    let include = get(get(params, "context"), "includeDeclaration");
    let yes = json("true");
    let files = get(snapshot, "files");
    let results = json("[]");
    var i = 0;
    unsafe* {
        while i < lsp_size(files) {
            let mark = lsp_mark();
            let file = lsp_item(files, i);
            let uri = lsp_item(file, 0);
            let ranges = lsp_item(file, 2);
            let edits = json("[]");
            var j = 0;
            while j < lsp_size(ranges) {
                let inner = lsp_mark();
                let entry = lsp_item(ranges, j);
                let span = lsp_item(entry, 0);
                if rename {
                    let edit = json("{}");
                    set(edit, "range", span);
                    set(edit, "newText", name);
                    lsp_push(edits, edit);
                } else if lsp_equal(include, yes) != 0 || lsp_equal(lsp_item(entry, 1), yes) == 0 {
                    lsp_push(results, location(uri, span));
                }
                lsp_release(inner);
                j += 1;
            }
            if rename {
                let change = json("{}");
                let doc = json("{}");
                set(doc, "uri", uri);
                set(doc, "version", lsp_item(file, 1));
                set(change, "textDocument", doc);
                set(change, "edits", edits);
                lsp_push(results, change);
            }
            lsp_release(mark);
            i += 1;
        }
    }
    if !rename { return results; }
    let workspace = json("{}");
    set(workspace, "documentChanges", results);
    return workspace;
}

fn request(method: i32, params: i32, reply: i32) {
    var result = 0;
    if is(method, "textDocument/semanticTokens/full") { result = semantic_tokens(params); }
    else if is(method, "textDocument/completion") { result = completion(params); }
    else if is(method, "textDocument/inlayHint") { result = inlay_hints(params); }
    else if is(method, "textDocument/formatting") { result = formatting(params); }
    else if is(method, "textDocument/codeAction") { result = quick_fixes(params); }
    else if is(method, "textDocument/signatureHelp") { result = signature_help(params); }
    else if is(method, "textDocument/references") { result = occurrences(params, false); }
    else if is(method, "textDocument/rename") { result = occurrences(params, true); }
    else if is(method, "textDocument/definition") { result = definition(params); }
    else if is(method, "textDocument/hover") || is(method, "textDocument/prepareRename") {
        let symbol = query("symbol", params);
        if get(symbol, "failure") != 0 { result = symbol; }
        else if symbol != 0 {
            let name = get(symbol, "name");
            if is(method, "textDocument/hover") {
                result = json("{}");
                let contents = json("{\"kind\":\"plaintext\"}");
                set(contents, "value", get(symbol, "signature"));
                set(result, "contents", contents);
            } else if can_rename(name) {
                result = json("{}");
                set(result, "placeholder", name);
            }
            if result != 0 { set(result, "range", get(symbol, "range")); }
        }
    } else {
        set(reply, "error", error(-32601, text("Method not found")));
        return;
    }
    let failure = get(result, "failure");
    if failure != 0 { set(reply, "error", error(-32602, failure)); }
    else { set(reply, "result", result); }
}

fn edit(method: i32, params: i32): bool {
    let doc = get(params, "textDocument");
    let uri = get(doc, "uri");
    if uri == 0 { return false; }
    var content = 0;
    unsafe* {
        if is(method, "textDocument/didClose") { return lsp_update(uri, 0, 0) != 0; }
        if is(method, "textDocument/didOpen") { content = get(doc, "text"); }
        if is(method, "textDocument/didChange") {
            let changes = get(params, "contentChanges");
            if lsp_size(changes) > 0 { content = get(lsp_item(changes, lsp_size(changes) - 1), "text"); }
        }
        if content == 0 { return false; }
        return lsp_update(uri, get(doc, "version"), content) != 0;
    }
}

pub extern "C" fn clust_server(): i32 {
    var revision: i64 = 0;
    var delay = -1;
    var shutdown = false;
    var tokens = false;
    var hints = false;
    while true {
        var message = 0;
        unsafe* { message = lsp_receive(revision, delay); }
        delay = -1;
        if message == 0 { return 0; }
        if message < 0 {
            if !shutdown {
                publish(-message);
                if tokens { refresh("workspace/semanticTokens/refresh", revision * 2); }
                if hints { refresh("workspace/inlayHint/refresh", revision * 2 + 1); }
            }
        } else {
            let method = get(message, "method");
            let id = get(message, "id");
            let params = get(message, "params");
            if is(method, "exit") {
                if shutdown { return 0; }
                return 1;
            }
            if method != 0 && id != 0 {
                let reply = packet();
                set(reply, "id", id);
                if shutdown { set(reply, "error", error(-32600, text("Server has shut down"))); }
                else if is(method, "initialize") {
                    let workspace = get(get(params, "capabilities"), "workspace");
                    tokens = supports(workspace, "semanticTokens");
                    hints = supports(workspace, "inlayHint");
                    set(reply, "result", capabilities());
                } else if is(method, "shutdown") {
                    shutdown = true;
                    set(reply, "result", 0);
                } else { request(method, params, reply); }
                unsafe* { send(reply); }
            } else if !shutdown && method != 0 {
                if is(method, "workspace/didChangeWatchedFiles") { delay = 0; }
                else if edit(method, params) { delay = 65; }
                if delay >= 0 { revision += 1; }
            }
        }
    }
    return 0;
}
