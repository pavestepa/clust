mod puro_demand;
mod puro_frames;
mod puro_search;
mod puro_scan;
mod puro_bytes;
mod puro_tuples;
mod puro_proof;
mod puro_reduce;
mod puro_identity;
mod puro_fields;
mod puro_ranges;
mod puro_graph;
mod puro_regions;
mod ir_regions;
mod puro_views;
mod puro_stream;
mod puro_columns;
mod ir_columns;
mod puro_arena;
mod ir_pool;
mod puro_network;
mod puro_conditional;
mod puro_trials;
mod puro_packed;
mod semantic;
mod semantic_cache;
mod semantic_typed;
mod semantic_bounds;
mod semantic_helpers;
mod semantic_values;
mod lira;
mod seal;
mod seal_buffers;
mod seal_calls;
mod frontier;
mod ir_buffers;
mod arco;
mod semantic_schedule;
mod semantic_incremental;
mod semantic_dense;
mod semantic_simd;
mod semantic_records;
mod semantic_match;
mod semantic_fold;
mod puro;
mod ir_reads;
mod ir_abi;
mod ir_worker;
mod ir_glue;
mod ir_shared;
mod ir_composite;
mod ir_fields;
mod ir_partial;
mod ir_weak;
mod ir_string;
mod ir_loops;
mod ir_frames;
mod ir_names;
mod ir_aliases;
mod ir_copy;
mod ir_cleanup;
mod ir_collections;
mod ir_body;
mod ir_effects;
mod ir_emit;
mod ir_expr;
mod ir_atomics;
mod ir_foreign;
mod ir_format;
mod ir_math;
mod ir_module;
mod ir_output;
mod ir_runtime;
mod ir_text;
mod ir_types;
mod ir_values;
mod contract_text;
mod suspension;
mod linked_tasks;
mod decimal;
mod construction_state;
mod validation;
mod provenance;
mod cleanup_loans;
mod structure;
mod exits;
mod live;
mod calls;
mod reachability;
mod flow;
mod flow_probe;
mod returns;
mod initialize;
mod claims;
mod hir;
mod bodies;
mod shared_calls;
mod io_calls;
mod atomics;
mod future;
mod modes;
mod specialize;
mod members;
mod patterns;
mod consume;
mod entries;
mod nominals;
mod value_types;
mod layout;
mod type_layout;
mod methods;
mod dispatch;
mod poly_types;
mod polymorphism;
mod bases;
mod base_calls;
mod defaults;
mod instantiation;
mod adapters;
mod interfaces;
mod forwarding;
mod preparation;
mod hierarchy;
mod signatures;
mod constants;
mod integer;
mod closures;
use crate.closures.prepare;
mod environment;
mod captures;
mod construction;
use crate.construction.validate;
mod arrays;
mod trusted;
mod symbols;
mod linker;
use crate.symbols.Table;
use crate.linker.link;
mod rewrite;
use crate.rewrite.rewrite;
use crate.loader.{File, Package};
use crate.diagnostic.append_name;
mod bundle;
mod loader;
mod visibility;
use crate.visibility.restriction;
use crate.modules.copy_path;
mod cells;
mod iteration;
mod attributes;
mod aggregates;
mod functions;
mod expressions;
mod types;
use crate.types.SyntaxNode;
mod modules;
mod cursor;
use crate.modules.{Binding, ModuleDecl, parse_modules};
use crate.cursor.Cursor;
mod alphabet;
mod lexer;
use crate.lexer.{Lexed, Token, TokenKind};
mod source;
mod transport;
mod diagnostic;
use core.string.String;
use crate.source.{Source, Span, SOURCE_MAX, valid_utf8};
use crate.diagnostic.{Diagnostic, DiagnosticNote};
use crate.transport.{read_input, byte, number, bytes, record, invalid_input};

fn read_number(input: Array<u8>, offset: usize): usize {
    assert(offset <= input.len() && input.len() - offset >= 8);
    var result: usize = 0;
    var index: usize = 0;
    while index < 8 {
        result = result | ((input[offset + index] as usize) << (index * 8));
        index += 1;
    }
    return result;
}

fn read_blob(input: Array<u8>, start: usize, length: usize): Array<u8> {
    var result: Array<u8> = [];
    result.reserve(length);
    var index: usize = 0;
    while index < length {
        result.push(input[start + index]);
        index += 1;
    }
    return result;
}

fn emit_source(source: Source, source_only: bool) {
    byte(80); byte(82); byte(48); byte(49);
    if source_only {
        record(4, 32 + source.name.len() + 8 * source.line_starts.len());
        number(source.id);
        number(source.name.len());
        bytes(source.name);
        number(source.text.len());
        number(source.line_starts.len());
        var line: usize = 0;
        while line < source.line_starts.len() {
            number(source.line_starts[line]);
            line += 1;
        }
    }
    var offset: usize = 0;
    let extra: usize = if source_only { 1 } else { 0 };
    while offset <= source.text.len() + extra {
        let location = source.location(offset);
        if location.present {
            record(1, 25);
            number(offset);
            byte(1);
            number(location.line);
            number(location.column);
        } else {
            record(1, 9);
            number(offset);
            byte(0);
        }
        offset += 1;
    }
}

fn emit_span(value: Span) {
    number(value.source);
    number(value.start);
    number(value.end);
}

fn emit_string(value: String) {
    number(value.len());
    var index: usize = 0;
    while index < value.len() {
        byte(value.at(index));
        index += 1;
    }
}

fn emit_diagnostic(value: Diagnostic, sources: Array<Source>) {
    let rendered = value.render(sources);
    var length: usize = 56 + value.code.len() + value.message.len() + rendered.len();
    var index: usize = 0;
    while index < value.notes.len() {
        length += 32 + value.notes[index].message.len();
        index += 1;
    }
    record(3, length);
    emit_span(value.span);
    number(value.code.len());
    index = 0;
    while index < value.code.len() {
        byte(value.code[index]);
        index += 1;
    }
    emit_string(value.message);
    number(value.notes.len());
    index = 0;
    while index < value.notes.len() {
        let note = value.notes[index];
        emit_span(note.span);
        emit_string(note.message);
        index += 1;
    }
    emit_string(rendered);
}

fn emit_span_probe(base: Span, role: usize) {
    let generated = base.synthetic(role);
    record(5, 120);
    emit_span(base);
    emit_span(generated);
    emit_span(generated.source_origin());
    emit_span(generated.synthetic(7));
    emit_span(base.join(Span.new(base.source, 0, SOURCE_MAX)));
}

fn emit_diagnostic_probes(sources: Array<Source>, id: usize, length: usize) {
    emit_span_probe(Span.new(id, 1, length + 1), 2);
    emit_span_probe(Span.new(id, SOURCE_MAX, SOURCE_MAX), SOURCE_MAX);
    emit_span_probe(Span.new(id, length, length), 65535);
    let primary = Span.new(id, 1, 2).synthetic(3);
    let message = String.new("source probe 🌍");
    var diagnostic = Diagnostic.new("E0001", message, primary);
    diagnostic.notes.push(DiagnosticNote.new(Span.new(id, length, length), String.new("end")));
    diagnostic.notes.push(DiagnosticNote.new(Span.new(id, length + 1, length + 1), String.new("past end")));
    diagnostic.notes.push(DiagnosticNote.new(Span.new(id + 1, 17, 18), String.new("missing")));
    diagnostic.notes.push(DiagnosticNote.new(Span.new(0, 0, 0), String.new("first")));
    emit_diagnostic(diagnostic, sources);
    let missing = Diagnostic.new("E0002", String.new("missing primary"), Span.new(id + 1, 3, 5));
    emit_diagnostic(missing, sources);
}

fn token_header(span: Span, tag: u8, size: usize) {
    record(2, 33 + size);
    emit_span(span);
    byte(tag);
}

fn emit_token(token: Token) {
    let span = token.span;
    match token.kind {
        TokenKind.Word(s) => { token_header(span, 1, s.len()); emit_string(s); },
        TokenKind.Integer(s) => { token_header(span, 2, s.len()); emit_string(s); },
        TokenKind.Float(s) => { token_header(span, 3, s.len()); emit_string(s); },
        TokenKind.StringLiteral(s) => { token_header(span, 4, s.len()); emit_string(s); },
        TokenKind.Character(c) => {
            token_header(span, 5, 4);
            number(4);
            let code = c as usize;
            var i: usize = 0;
            while i < 4 { byte(((code >> (i * 8)) & 255) as u8); i += 1; }
        },
        TokenKind.Symbol(s) => {
            token_header(span, 6, s.len());
            number(s.len());
            var i: usize = 0;
            while i < s.len() { byte(s[i]); i += 1; }
        },
        TokenKind.Newline => { token_header(span, 7, 0); number(0); },
        TokenKind.Eof => { token_header(span, 8, 0); number(0); },
    };
}

fn emit_lexer(sources: Array<Source>, id: usize) {
    var result = Lexed.new(id);
    result.run(sources[id].text);
    var i: usize = 0;
    while i < result.tokens.len() { emit_token(result.tokens[i]); i += 1; }
    i = 0;
    while i < result.diagnostics.len() { emit_diagnostic(result.diagnostics[i], sources); i += 1; }
}

fn emit_typed(node: crate.hir.Node) {
    record(24,58);
    byte(node.kind);
    byte(node.flags);
    emit_span(node.span);
    number(node.slot);
    number((node.bits & 18446744073709551615) as usize);
    number((node.bits >> 64) as usize);
    number(node.children.len());
    record(8,8+node.name.len());
    emit_string(node.name);
    record(8,8+node.ty.len());
    emit_string(node.ty);
    var i: usize = 0;
    while i < node.children.len() { emit_typed(node.children[i]); i += 1; }
}

fn project_phase(tag: u8): bool {
    return tag==74 || tag==75 || tag==76 || tag==72 || tag==84 ||
           tag==68 || tag==66 || tag==81 || tag==71 || tag==89;
}

fn flow_phase(tag: u8): bool {
    return tag==77 || tag==78 || tag==86 || tag==73 || tag==79 || tag==83 || tag==87 || tag==88 || tag==70;
}

fn main(): i32 {
    let input = read_input();
    if input.len() >= 4 && input[0] == 80 && input[2] == 48 &&
       ((input[3]==49 && project_phase(input[1])) || (input[3]==50 && flow_phase(input[1]))) {
        return project(input);
    }
    if input.len() < 28 { return invalid_input(); }
    if input[0] != 80 || (input[1] != 67 && input[1] != 83 && input[1] != 77 && input[1] != 73 && input[1] != 86) || input[2] != 48 || input[3] != 49 {
        return invalid_input();
    }
    let id = read_number(input, 4);
    if id > 1024 { return invalid_input(); }
    let name_length = read_number(input, 12);
    if name_length > input.len() - 28 { return invalid_input(); }
    let text_length = read_number(input, 20 + name_length);
    if text_length != input.len() - 28 - name_length { return invalid_input(); }
    let name = read_blob(input, 20, name_length);
    let text = read_blob(input, 28 + name_length, text_length);
    if !valid_utf8(name) || !valid_utf8(text) { return invalid_input(); }
    let source = Source.new(id, name, text);
    let source_only = input[1] == 83;
    emit_source(source, source_only);
    var sources: Array<Source> = [];
    var index: usize = 0;
    while index < id {
        let empty_name: Array<u8> = [];
        let empty_text: Array<u8> = [];
        sources.push(Source.new(index, empty_name, empty_text));
        index += 1;
    }
    let length = source.text.len();
    sources.push(source);
    if source_only { emit_diagnostic_probes(sources, id, length); }
    else if input[1] == 77 || input[1] == 73 || input[1] == 86 { module_probe(sources, id, input[1] == 73, input[1] == 86); }
    else { emit_lexer(sources, id); }
    record(255, 0);
    return 0;
}

fn emit_path(path: Array<String>) {
    var i: usize = 0;
    while i < path.len() {
        record(8, 8 + path[i].len());
        emit_string(path[i]);
        i += 1;
    }
}

fn emit_bindings(bindings: Array<Binding>) {
    var i: usize = 0;
    while i < bindings.len() {
        record(7, 17 + bindings[i].alias.len());
        byte(if bindings[i].glob { 1 } else { 0 });
        number(bindings[i].path.len());
        emit_string(bindings[i].alias);
        emit_path(bindings[i].path);
        i += 1;
    }
}

fn emit_modules(items: Array<ModuleDecl>) {
    var i: usize = 0;
    while i < items.len() {
        emit_nodes(items[i].attrs);
        record(6, 58 + items[i].name.len());
        emit_span(items[i].span);
        byte(if items[i].hidden { 1 } else { 0 });
        byte(if items[i].inline_body { 1 } else { 0 });
        number(items[i].children.len());
        number(items[i].scope.len());
        number(items[i].bindings.len());
        emit_string(items[i].name);
        emit_path(items[i].scope);
        emit_bindings(items[i].bindings);
        if items[i].node_tag != 0 {
            record(items[i].node_tag, 8);
            number(items[i].nodes.len());
            emit_nodes(items[i].nodes);
        }
        emit_modules(items[i].children);
        i += 1;
    }
}

fn module_probe(sources: Array<Source>, id: usize, trusted: bool, scopes: bool) {
    var scan = Lexed.new(id);
    scan.run(sources[id].text);
    if scan.diagnostics.len() > 0 {
        var index: usize = 0;
        while index < scan.diagnostics.len() {
            emit_diagnostic(scan.diagnostics[index], sources);
            index += 1;
        }
        return;
    }
    var cursor = Cursor.new(scan.tokens);
    cursor.trusted = trusted;
    var items: Array<ModuleDecl> = [];
    var errors: Array<Diagnostic> = [];
    parse_modules(cursor, items, errors);
    if errors.len() > 0 { emit_diagnostic(errors[0], sources); }
    else if scopes {
        let path: Array<String> = [];
        emit_scopes(items, path, sources);
    } else { emit_modules(items); }
}

fn emit_nodes(nodes: Array<SyntaxNode>) {
    var i: usize = 0;
    while i < nodes.len() {
        record(9, 42);
        byte(nodes[i].kind);
        byte(nodes[i].flags);
        emit_span(nodes[i].span);
        number(nodes[i].names.len());
        number(nodes[i].children.len());
        emit_path(nodes[i].names);
        emit_nodes(nodes[i].children);
        i += 1;
    }
}

fn emit_scopes(items: Array<ModuleDecl>, path: Array<String>, sources: Array<Source>) {
    var i: usize = 0;
    while i < items.len() {
        var errors: Array<Diagnostic> = [];
        let depth = restriction(items[i], path, errors);
        if errors.len() > 0 { emit_diagnostic(errors[0], sources); }
        else {
            record(18, 9);
            byte(if items[i].hidden || items[i].scope.len() > 0 { 1 } else { 0 });
            number(depth);
            var j: usize = 0;
            while j < depth {
                record(8, 8 + path[j].len());
                emit_string(path[j]);
                j += 1;
            }
        }
        if items[i].inline_body {
            var nested = copy_path(path);
            var name = String.new("");
            name.append_string(items[i].name);
            nested.push(name);
            emit_scopes(items[i].children, nested, sources);
        }
        i += 1;
    }
}

// PJ01 uses a package-relative UTF-8 overlay. The first file is the entry.
fn valid_path(path: Array<u8>, entry: bool): bool {
    var start: usize = 0;
    var i: usize = 0;
    while i <= path.len() {
        if i < path.len() && path[i] == 0 { return false; }
        if i == path.len() || path[i] == 47 {
            if entry && i < path.len() { return false; }
            if i == start || (path[start] == 46 && (i-start == 1 || (i-start == 2 && path[start+1] == 46))) { return false; }
            start = i+1;
        }
        i += 1;
    }
    return true;
}

fn project(input: Array<u8>): i32 {
    if input.len() < 12 { return invalid_input(); }
    let count = read_number(input, 4);
    if count == 0 || count > 4096 { return invalid_input(); }
    var files: Array<File> = [];
    var offset: usize = 12;
    while files.len() < count {
        if input.len() - offset < 16 { return invalid_input(); }
        let length = read_number(input, offset);
        if length == 0 || length > input.len() - offset - 16 { return invalid_input(); }
        let path = read_blob(input, offset + 8, length);
        offset += length + 8;
        let size = read_number(input, offset);
        if size > input.len() - offset - 8 { return invalid_input(); }
        let body = read_blob(input, offset + 8, size);
        offset += size + 8;
        if !valid_utf8(path) || !valid_utf8(body) || !valid_path(path,files.len()==0) { return invalid_input(); }
        var name = String.new("");
        append_name(name, path);
        var j: usize = 0;
        while j < files.len() {
            if files[j].name.equals(name) { return invalid_input(); }
            j += 1;
        }
        files.push(File.new(name, body));
    }
    if offset != input.len() { return invalid_input(); }
    var package = Package.new();
    package.load(files);
    byte(80); byte(82); byte(48); byte(49);
    var i: usize = 0;
    while i < package.sources.len() {
        record(20, package.sources[i].name.len());
        bytes(package.sources[i].name);
        i += 1;
    }
    i = 0;
    while i < package.errors.len() {
        emit_diagnostic(package.errors[i], package.sources);
        i += 1;
    }
    if package.errors.len() == 0 {
        var table = Table.new();
        var errors: Array<Diagnostic> = [];
        link(table, package, errors);
        var result: Array<ModuleDecl> = [];
        rewrite(table, package, result, errors);
        if input[1] == 75 && errors.len() == 0 { validate(result,errors); }
        if errors.len() > 0 { emit_diagnostic(errors[0], package.sources); }
        else if input[1] == 71 || input[1] == 89 || flow_phase(input[1]) {
            var declarations: Array<ModuleDecl> = [];
            var symbols: Array<crate.adapters.Symbol> = [];
            crate.preparation.declarations(result,declarations,symbols,errors);
            var entries: Array<crate.entries.Entry> = [];
            let registry = crate.nominals.Registry.new(crate.constants.Values.new());
            var queue = crate.specialize.Queue.new(registry,0);
            if errors.len()==0 { crate.entries.collect(declarations,queue.types,entries,errors); }
            var functions: Array<crate.hir.Node> = [];
            queue.feedback = input[1]==70;
            if input[1]!=71 && errors.len()==0 { crate.bodies.check(declarations,entries,queue,functions,errors); }
            if queue.feedback && errors.len()==0 { crate.bodies.feedback(declarations,entries,queue,functions,errors); }
            var j: usize = 0;
            if flow_phase(input[1]) && errors.len()==0 {
                let first = if result.len()>0 {crate.loader.site(result[0].span)} else {Span.new(0,0,0)};
                if queue.feedback { crate.suspension.exports(functions,symbols); }
                crate.flow_probe.program(functions,queue.types,declarations,input[1],queue.remaining,first,errors);
            }
            while input[1]==89 && j<functions.len() && errors.len()==0 { emit_typed(functions[j]); j += 1; }
            j = 0;
            while j < errors.len() { emit_diagnostic(errors[j],package.sources); j += 1; }
            j = 0;
            while input[1]==71 && j < entries.len() && errors.len()==0 {
                record(22,17);
                byte(if entries[j].template { 1 } else { 0 });
                number(entries[j].id);
                number(entries[j].types.len());
                record(8,8+entries[j].name.len());
                emit_string(entries[j].name);
                var k: usize = 0;
                while k < entries[j].types.len() {
                    record(23,18);
                    byte(entries[j].modes[k]);
                    byte(entries[j].types[k].properties());
                    number(entries[j].types[k].size as usize);
                    number(entries[j].types[k].align as usize);
                    record(8,8+entries[j].types[k].name.len());
                    emit_string(entries[j].types[k].name);
                    k += 1;
                }
                j += 1;
            }
        }
        else if input[1] != 74 && input[1] != 75 {
            var lowered: Array<ModuleDecl> = [];
            var symbols: Array<crate.adapters.Symbol> = [];
            if input[1] == 81 { crate.preparation.declarations(result,lowered,symbols,errors); }
            else if input[1] == 66 { crate.preparation.bases(result,lowered,symbols,errors); }
            else if input[1] == 68 { crate.preparation.defaults(result,lowered,symbols,errors); }
            else if input[1] == 84 { crate.preparation.inner(result,lowered,symbols,errors); }
            else if input[1] == 72 { crate.preparation.application(result,lowered,errors); }
            else { prepare(result,lowered,errors); }
            if errors.len() > 0 { emit_diagnostic(errors[0],package.sources); }
            else {
                emit_modules(lowered);
                var index: usize = 0;
                while input[1] == 84 && index < symbols.len() {
                    let flag: u8 = if symbols[index].is_export { 4 } else { symbols[index].flags };
                    record(21,1);
                    byte(flag);
                    record(8,8+symbols[index].name.len()); emit_string(symbols[index].name);
                    record(8,8+symbols[index].symbol.len()); emit_string(symbols[index].symbol);
                    if (flag & 1)!=0 { record(8,8+symbols[index].library.len()); emit_string(symbols[index].library); }
                    if (flag & 2)!=0 { record(8,8+symbols[index].safety.len()); emit_string(symbols[index].safety); }
                    index += 1;
                }
            }
        } else { emit_modules(result); }
    }
    record(255, 0);
    return 0;
}

// An overlay miss must never fall back to reading the host filesystem.
mod disk {
    use core.string.String;
    pub fn regular(path: String): bool { return false; }
    pub fn canonical(path: String, var errors: Array<String>): String {
        assert(false);
        return String.new("");
    }
    pub fn read_file(path: String, var errors: Array<String>): Array<u8> {
        assert(false);
        let empty: Array<u8> = [];
        return empty;
    }
}

// These target-independent probes do not bind a native stream owner.
mod native_tools {
    pub fn darwin(): bool { return false; }
}
