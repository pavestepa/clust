use crate.disk.{regular, canonical, read_file};
use core.string.String;
use core.option.Option;
use crate.bundle.{library, embedded};
use crate.lexer.{Lexed, Token};
use crate.cursor.{Cursor, token_word, token_at};
use crate.source.{Source, Span};
use crate.diagnostic.{Diagnostic, append_name};
use crate.expressions.copy_name;
use crate.modules.{ModuleDecl, parse_modules, spelling, is_word, copy_path};
use crate.visibility.restriction;

pub class File {
    pub name: String;
    pub text: Array<u8>;
    new(name: String, text: Array<u8>) {
        self.name = name;
        self.text = text;
    }
}

pub class Unit {
    pub path: Array<String>;
    pub items: Array<ModuleDecl>;
    pub builtin: String;
    new(path: Array<String>, items: Array<ModuleDecl>, builtin: String) {
        self.path = path;
        self.items = items;
        self.builtin = builtin;
    }
}

pub fn before(a: String, b: String): bool {
    var i: usize = 0;
    while i < a.len() && i < b.len() {
        if a.at(i) != b.at(i) { return a.at(i) < b.at(i); }
        i += 1;
    }
    return a.len() < b.len();
}

fn path_before(a: Array<String>, b: Array<String>): bool {
    var i: usize = 0;
    while i < a.len() && i < b.len() {
        if !a[i].equals(b[i]) { return before(a[i], b[i]); }
        i += 1;
    }
    return a.len() < b.len();
}

pub fn prefix(a: Array<String>, b: Array<String>, length: usize): bool {
    if length > a.len() || length > b.len() { return false; }
    var i: usize = 0;
    while i < length {
        if !a[i].equals(b[i]) { return false; }
        i += 1;
    }
    return true;
}

pub fn contains(names: Array<String>, name: String): bool {
    var i: usize = 0;
    while i < names.len() {
        if names[i].equals(name) { return true; }
        i += 1;
    }
    return false;
}

fn request(var names: Array<String>, name: String) {
    if !contains(names, name) { names.push(copy_name(name)); }
}

fn requests(tokens: Array<Token>, var names: Array<String>) {
    var bracket = false;
    var method = false;
    var i: usize = 0;
    while i < tokens.len() {
        if token_word(tokens[i], "weak") { request(names, String.new("weak")); }
        if token_word(tokens[i], "Array") { request(names, String.new("vec")); }
        if token_at(tokens[i], 0, "[") { bracket = true; }
        if token_at(tokens[i], 0, ".") && i + 1 < tokens.len() {
            if i > 0 && token_word(tokens[i-1], "core") && is_word(tokens[i+1]) {
                request(names, spelling(tokens[i+1]));
            }
            if token_word(tokens[i+1], "push") || token_word(tokens[i+1], "pop") ||
               token_word(tokens[i+1], "reserve") || token_word(tokens[i+1], "capacity") ||
               token_word(tokens[i+1], "clear") || token_word(tokens[i+1], "drop_last") || token_word(tokens[i+1], "at") ||
               token_word(tokens[i+1], "is_empty") || token_word(tokens[i+1], "insert") ||
               token_word(tokens[i+1], "remove") || token_word(tokens[i+1], "swap") ||
               token_word(tokens[i+1], "reverse") || token_word(tokens[i+1], "extend") ||
               token_word(tokens[i+1], "contains") || token_word(tokens[i+1], "retain") ||
               token_word(tokens[i+1], "set") ||
               token_word(tokens[i+1], "len") { method = true; }
        }
        i += 1;
    }
    if bracket && method { request(names, String.new("vec")); }
}

fn reject_rust(items: Array<ModuleDecl>, var errors: Array<Diagnostic>): bool {
    var i: usize = 0;
    while i < items.len() {
        var j: usize = 0;
        while j < items[i].attrs.len() {
            if items[i].attrs[j].flags == 7 {
                errors.push(Diagnostic.new("E0505", String.new("application Rust imports are retired; use extern C and FFI"), site(items[i].span)));
                return true;
            }
            j += 1;
        }
        if reject_rust(items[i].children, errors) { return true; }
        i += 1;
    }
    return false;
}

fn find_file(files: Array<File>, name: String): usize {
    var i: usize = 0;
    while i < files.len() {
        if files[i].name.equals(name) { return i; }
        i += 1;
    }
    return files.len();
}

pub fn bytes(name: String): Array<u8> {
    var data: Array<u8> = [];
    data.reserve(name.len());
    var i: usize = 0;
    while i < name.len() { data.push(name.at(i)); i += 1; }
    return data;
}

pub class Package {
    pub units: Array<Unit>;
    pub order: Array<usize>;
    pub sources: Array<Source>;
    pub errors: Array<Diagnostic>;
    needed: Array<String>;
    loaded: Array<String>;
    local_core: bool;
    new() {
        let units: Array<Unit> = [];
        let order: Array<usize> = [];
        let sources: Array<Source> = [];
        let errors: Array<Diagnostic> = [];
        let needed: Array<String> = [];
        let loaded: Array<String> = [];
        self.units = units;
        self.order = order;
        self.sources = sources;
        self.errors = errors;
        self.needed = needed;
        self.loaded = loaded;
        self.local_core = false;
    }

    fn file(var self, files: Array<File>, path: Array<String>, name: String, text: Array<u8>, builtin: String) {
        if contains(self.loaded, name) {
            self.errors.push(Diagnostic.new("E0501", String.new("a source file cannot declare itself recursively"), Span.new(0,0,0)));
            return;
        }
        self.loaded.push(copy_name(name));
        let id = self.sources.len();
        self.sources.push(Source.new(id, bytes(name), text));
        var scan = Lexed.new(id);
        scan.run(self.sources[id].text);
        requests(scan.tokens, self.needed);
        if scan.diagnostics.len() > 0 {
            var j: usize = 0;
            while j < scan.diagnostics.len() {
                self.errors.push(Diagnostic.new(scan.diagnostics[j].code, copy_name(scan.diagnostics[j].message), site(scan.diagnostics[j].span)));
                j += 1;
            }
            return;
        }
        var c = Cursor.new(scan.tokens);
        c.trusted = builtin.len() > 0;
        var items: Array<ModuleDecl> = [];
        var errors: Array<Diagnostic> = [];
        parse_modules(c, items, errors);
        if errors.len() > 0 {
            self.errors.push(Diagnostic.new(errors[0].code, copy_name(errors[0].message), site(errors[0].span)));
            return;
        }
        if !c.trusted && reject_rust(items, self.errors) { return; }
        self.unit(files, path, items, builtin);
    }

    fn external(var self, files: Array<File>, path: Array<String>, span: Span) {
        var directory = String.new("");
        var end = files[0].name.len();
        while end > 0 && files[0].name.at(end-1) != 47 { end -= 1; }
        var k: usize = 0;
        var root: Array<u8> = [];
        while k < end { root.push(files[0].name.at(k)); k += 1; }
        append_name(directory,root);
        var flat = copy_name(directory);
        var i: usize = 0;
        while i < path.len() {
            if i > 0 { flat.append("/"); }
            flat.append_string(path[i]);
            i += 1;
        }
        var nested = copy_name(flat);
        var rust = copy_name(flat);
        var rust_nested = copy_name(flat);
        flat.append(".cl");
        nested.append("/mod.cl");
        let a = find_file(files, flat);
        let b = find_file(files, nested);
        let found_flat = a < files.len() || regular(flat);
        let found_nested = b < files.len() || regular(nested);
        if found_flat && found_nested {
            self.errors.push(Diagnostic.new("E0501", String.new("module has both name.cl and name/mod.cl"), span));
            return;
        }
        if !found_flat && !found_nested {
            rust.append(".rs");
            rust_nested.append("/mod.rs");
            let retired = regular(rust) || regular(rust_nested);
            var message = if retired { String.new("application Rust module '") } else { String.new("module file not found for '") };
            message.append_string(path[path.len()-1]);
            if retired { message.append("' is retired; use extern C and FFI"); }
            else { message.append("'"); }
            self.errors.push(Diagnostic.new("E0501", message, span));
            return;
        }
        let index = if found_flat { a } else { b };
        if index < files.len() {
            self.file(files, path, copy_name(files[index].name), files[index].text.copy(), String.new(""));
            return;
        }
        var errors: Array<String> = [];
        let filename = if found_flat { canonical(flat,errors) } else { canonical(nested,errors) };
        if errors.len() == 0 {
            var j: usize = 0;
            while j < directory.len() && j < filename.len() && directory.at(j) == filename.at(j) { j += 1; }
            if j != directory.len() {
                self.errors.push(Diagnostic.new("E0501", String.new("module escapes package root"), span));
                return;
            }
            let data = read_file(filename,errors);
            if errors.len() == 0 {
                self.file(files,path,filename,data,String.new(""));
                return;
            }
        }
        self.errors.push(Diagnostic.new("E0501",copy_name(errors[0]),span));
    }

    fn unit(var self, files: Array<File>, path: Array<String>, var items: Array<ModuleDecl>, builtin: String) {
        if path.len() > 32 {
            let at = if items.len() > 0 { site(items[0].span) } else { Span.new(self.sources.len()-1,0,0) };
            self.errors.push(Diagnostic.new("E0201", String.new("module nesting limit exceeded"), at));
            return;
        }
        var seen: Array<String> = [];
        var pending = reverse_items(items);
        var declarations: Array<ModuleDecl> = [];
        while pending.len() > 0 {
            var item = match pending.pop() {
                Option.Some(value) => value,
                Option.None => { assert(false); return; },
            };
            let previous = self.errors.len();
            restriction(item, path, self.errors);
            if previous == self.errors.len() {
                var j: usize = 0;
                while j < item.bindings.len() {
                    let segments = copy_path(item.bindings[j].path);
                    if segments.len() > 0 && segments[0].equals(String.new("core")) {
                        if segments.len() == 1 { request(self.needed, String.new("*")); }
                        else { request(self.needed, segments[1]); }
                    }
                    j += 1;
                }
                if item.node_tag == 0 && item.name.len() > 0 {
                    if contains(seen, item.name) {
                        self.errors.push(Diagnostic.new("E0301", String.new("duplicate module declaration"), site(item.span)));
                    } else {
                        seen.push(copy_name(item.name));
                        if path.len() == 0 && item.name.equals(String.new("core")) { self.local_core = true; }
                        var child = copy_path(path);
                        child.push(copy_name(item.name));
                        if item.inline_body {
                            var children = reverse_items(item.children);
                            var body = reverse_items(children);
                            self.unit(files, child, body, String.new(""));
                        } else { self.external(files, child, site(item.span)); }
                    }
                }
            }
            declarations.push(item);
        }
        self.units.push(Unit.new(copy_path(path), declarations, copy_name(builtin)));
    }

    pub fn load(var self, files: Array<File>) {
        let root: Array<String> = [];
        self.file(files, root, copy_name(files[0].name), files[0].text.copy(), String.new(""));
        if !self.local_core && self.needed.len() > 0 {
            let available = library();
            var included: Array<String> = [];
            while true {
                let pending = copy_path(self.needed);
                let previous = included.len();
                var i: usize = 0;
                while i < available.len() {
                    if !contains(included, available[i]) && (contains(pending, available[i]) || contains(pending, String.new("*"))) {
                        included.push(copy_name(available[i]));
                        var path: Array<String> = [];
                        path.push(String.new("core"));
                        path.push(copy_name(available[i]));
                        var name = String.new("core.");
                        name.append_string(available[i]);
                        self.file(files, path, name, bytes(String.new(embedded(available[i]))), copy_name(available[i]));
                    }
                    i += 1;
                }
                if included.len() == previous { break; }
            }
            var path: Array<String> = [];
            path.push(String.new("core"));
            let empty: Array<ModuleDecl> = [];
            self.units.push(Unit.new(path, empty, String.new("")));
        }
        var i: usize = 0;
        while i < self.units.len() {
            var j = i;
            self.order.push(i);
            while j > 0 && path_before(self.units[i].path, self.units[self.order[j-1]].path) {
                let prior = self.order[j-1];
                self.order.set(j, prior);
                j -= 1;
            }
            self.order.set(j, i);
            i += 1;
        }
    }
}

fn reverse_items(var items: Array<ModuleDecl>): Array<ModuleDecl> {
    var reversed: Array<ModuleDecl> = [];
    while items.len() > 0 {
        match items.pop() {
            Option.Some(value) => { reversed.push(value); },
            Option.None => { assert(false); },
        };
    }
    return reversed;
}

pub fn site(span: Span): Span { return Span.new(span.source, span.start, span.end); }
