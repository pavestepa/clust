use crate.attributes.{attributes, foreign};
use crate.aggregates.{aggregate, end_item};
use crate.functions.function;
use crate.expressions.expr;
use crate.types.{SyntaxNode, enum_body, ty};
use core.string.String;
use crate.cursor.Cursor;
use crate.lexer.{Token, TokenKind};
use crate.diagnostic.Diagnostic;
use crate.source.Span;

pub class Binding {
    pub path: Array<String>;
    pub alias: String;
    pub glob: bool;
    new(path: Array<String>, alias: String, glob: bool) {
        self.path = path;
        self.alias = alias;
        self.glob = glob;
    }
}

pub fn valid_name(c: Cursor, var errors: Array<Diagnostic>): bool {
    if unsupported(c, errors) { return false; }
    if !is_word(c.tokens[c.pos]) { errors.push(c.error("expected identifier")); return false; }
    if reserved(c) { errors.push(c.error("expected identifier, found reserved keyword")); return false; }
    return true;
}

fn visibility(var c: Cursor, var scope: Array<String>, var errors: Array<Diagnostic>) {
    let qualified = c.eat_word("in");
    let valid_root = c.word("crate") || c.word("super") || c.word("self");
    while true {
        if !valid_name(c, errors) { return; }
        scope.push(spelling(c.tokens[c.pos]));
        c.bump();
        if !qualified || !c.eat(".") { break; }
    }
    if !c.eat(")") { errors.push(c.error("expected ')'")); return; }
    if !valid_root { errors.push(c.error("visibility must start with crate, self or super")); }
}

pub fn copy_path(path: Array<String>): Array<String> {
    var result: Array<String> = [];
    var i: usize = 0;
    while i < path.len() {
        var segment = String.new("");
        segment.append_string(path[i]);
        result.push(segment);
        i += 1;
    }
    return result;
}

fn use_tree(var c: Cursor, prefix: Array<String>, var bindings: Array<Binding>, var errors: Array<Diagnostic>) {
    if !c.enter() { errors.push(c.nesting_error()); return; }
    use_inner(c, prefix, bindings, errors);
    c.leave();
}

fn use_inner(var c: Cursor, prefix: Array<String>, var bindings: Array<Binding>, var errors: Array<Diagnostic>) {
    c.lines();
    if c.eat("{") {
        c.lines();
        while !c.at("}") {
            use_tree(c, prefix, bindings, errors);
            if errors.len() > 0 { return; }
            c.lines();
            if !c.eat(",") { break; }
            c.lines();
        }
        if !c.eat("}") { errors.push(c.error("expected '}'")); }
        return;
    }
    var path = copy_path(prefix);
    if c.eat("*") { bindings.push(Binding.new(path, String.new(""), true)); return; }
    if !c.word("weak") && !valid_name(c, errors) { return; }
    if !c.word("self") || path.len() == 0 { path.push(spelling(c.tokens[c.pos])); }
    c.bump();
    if c.eat(".*") { bindings.push(Binding.new(path, String.new(""), true)); return; }
    if c.eat(".") { use_tree(c, path, bindings, errors); return; }
    if c.eat_word("as") {
        if !valid_name(c, errors) { return; }
        let alias = spelling(c.tokens[c.pos]);
        c.bump();
        bindings.push(Binding.new(path, alias, false));
    } else { bindings.push(Binding.new(path, String.new(""), false)); }
}

fn deprecated(bindings: Array<Binding>): bool {
    var i: usize = 0;
    while i < bindings.len() {
        if bindings[i].path.len() >= 2 {
            if bindings[i].path[0].equals(String.new("core")) && bindings[i].path[1].equals(String.new("weak")) { return true; }
        }
        i += 1;
    }
    return false;
}

pub class ModuleDecl {
    pub attrs: Array<SyntaxNode>;
    pub nodes: Array<SyntaxNode>;
    pub node_tag: u8;
    pub scope: Array<String>;
    pub bindings: Array<Binding>;
    pub name: String;
    pub hidden: bool;
    pub inline_body: bool;
    pub children: Array<ModuleDecl>;
    pub span: Span;
    new(attrs: Array<SyntaxNode>, nodes: Array<SyntaxNode>, node_tag: u8, scope: Array<String>, bindings: Array<Binding>, name: String, hidden: bool, inline_body: bool, children: Array<ModuleDecl>, span: Span) {
        self.scope = scope;
        self.attrs = attrs;
        self.nodes = nodes;
        self.node_tag = node_tag;
        self.bindings = bindings;
        self.name = name;
        self.hidden = hidden;
        self.inline_body = inline_body;
        self.children = children;
        self.span = span;
    }
}

pub fn spelling(token: Token): String {
    var name = String.new("");
    match token.kind {
        TokenKind.Word(value) => { name.append_string(value); },
        _ => { assert(false); },
    };
    return name;
}

pub fn is_word(token: Token): bool {
    let found: bool = match token.kind { TokenKind.Word(_) => true, _ => false, };
    return found;
}

fn reserved(c: Cursor): bool {
    if c.word("fn") || c.word("let") || c.word("var") || c.word("return") { return true; }
    if c.word("break") || c.word("continue") || c.word("if") || c.word("else") { return true; }
    if c.word("while") || c.word("loop") || c.word("match") || c.word("class") { return true; }
    if c.word("struct") || c.word("enum") || c.word("interface") || c.word("const") { return true; }
    if c.word("new") || c.word("unsafe") || c.word("extern") || c.word("mod") { return true; }
    if c.word("use") || c.word("from") || c.word("weak") || c.word("ref") { return true; }
    if c.word("as") || c.word("true") || c.word("false") { return true; }
    return false;
}

pub fn unsupported(c: Cursor, var errors: Array<Diagnostic>): bool {
    if c.word("constructor") || c.word("destructor") || c.word("this") || c.word("virtual") || c.word("override") || c.word("public") || c.word("private") || c.word("import") || c.word("export") {
        errors.push(c.error("experimental syntax is not part of Clust"));
    } else if c.word("async") || c.word("await") || c.word("task_scope") || c.word("transfer") {
        errors.push(Diagnostic.new("E0100", String.new("concurrency is not supported in Clust 0.1"), c.span()));
    } else if c.word("owns") || c.word("type") {
        errors.push(Diagnostic.new("E0106", String.new("ownership annotations or associated types is not supported in Clust 0.1"), c.span()));
    } else if c.at("...") {
        errors.push(Diagnostic.new("E0101", String.new("variadics is not supported in Clust 0.1"), c.span()));
    } else if c.at("?") {
        errors.push(Diagnostic.new("E0107", String.new("propagation; use match is not supported in Clust 0.1"), c.span()));
    } else if c.at("..") || c.at("..=") {
        errors.push(Diagnostic.new("E0103", String.new("range expressions is not supported in Clust 0.1"), c.span()));
    } else { return false; }
    return true;
}

pub fn parse_modules(var c: Cursor, var items: Array<ModuleDecl>, var errors: Array<Diagnostic>) {
    c.separators();
    while !c.eof() || c.depth > 0 {
        if c.depth > 0 && c.at("}") { return; }
        let start = c.span();
        if unsupported(c, errors) { return; }
        var attrs: Array<SyntaxNode> = [];
        let derived = attributes(c, attrs, errors);
        if errors.len() > 0 { return; }
        let hidden = !c.eat_word("pub");
        var scope: Array<String> = [];
        if !hidden && c.eat("(") {
            visibility(c, scope, errors);
            if errors.len() > 0 { return; }
        }
        var bindings: Array<Binding> = [];
        var children: Array<ModuleDecl> = [];
        var nodes: Array<SyntaxNode> = [];
        var record = false;
        var a: usize = 0;
        while a<attrs.len() {
            if attrs[a].flags==6 {
                if record || !c.word("struct") { errors.push(c.error("repr(C) requires one struct declaration")); return; }
                record = true;
            }
            a += 1;
        }
        if c.eat_word("extern") {
            let foreign_tag = foreign(c, hidden, attrs, nodes, errors);
            if errors.len() > 0 { return; }
            items.push(ModuleDecl.new(attrs, nodes, foreign_tag, scope, bindings, String.new(""), hidden, false, children, start.join(c.last)));
            c.separators();
            continue;
        }
        if c.word("interface") || c.word("class") || c.word("struct") {
            let signature = c.word("interface");
            let tag: u8 = if signature { 13 } else if c.word("struct") { 15 } else { 14 };
            c.bump();
            if !valid_name(c, errors) { return; }
            let aggregate_name = spelling(c.tokens[c.pos]);
            c.bump();
            aggregate(c, signature, record, nodes, errors);
            if errors.len() > 0 { return; }
            items.push(ModuleDecl.new(attrs, nodes, tag, scope, bindings, aggregate_name, hidden, false, children, start.join(c.last)));
            c.separators();
            continue;
        }
        let function_start = c.span();
        let unsafe_fn = c.eat_word("unsafe");
        if unsafe_fn && !c.word("fn") { errors.push(c.error("expected fn after unsafe")); return; }
        if c.eat_word("fn") {
            if !valid_name(c, errors) { return; }
            let function_name = spelling(c.tokens[c.pos]);
            c.bump();
            var declaration = function(c, function_start, 0, errors);
            if unsafe_fn {
                if (declaration.flags & 1)!=0 { errors.push(c.error("unsafe functions must be synchronous")); return; }
                declaration.flags = declaration.flags | 32;
            }
            nodes.push(declaration);
            if errors.len() > 0 { return; }
            if derived { errors.push(c.error("copy derivation requires an aggregate or enum")); return; }
            items.push(ModuleDecl.new(attrs, nodes, 12, scope, bindings, function_name, hidden, false, children, start.join(c.last)));
            c.separators();
            continue;
        }
        if c.eat_word("const") {
            if !valid_name(c, errors) { return; }
            let constant = spelling(c.tokens[c.pos]);
            c.bump();
            if !c.eat(":") { errors.push(c.error("expected ':'")); return; }
            c.lines();
            nodes.push(ty(c, errors));
            if errors.len() > 0 { return; }
            if !c.eat("=") { errors.push(c.error("expected '='")); return; }
            c.lines();
            nodes.push(expr(c, 0, false, errors));
            if errors.len() > 0 { return; }
            end_item(c, errors);
            if errors.len() > 0 { return; }
            items.push(ModuleDecl.new(attrs, nodes, 11, scope, bindings, constant, hidden, false, children, start.join(c.last)));
            c.separators();
            continue;
        }
        if c.eat_word("enum") {
            if !valid_name(c, errors) { return; }
            let enum_name = spelling(c.tokens[c.pos]);
            c.bump();
            enum_body(c, nodes, errors);
            if errors.len() > 0 { return; }
            items.push(ModuleDecl.new(attrs, nodes, 10, scope, bindings, enum_name, hidden, false, children, start.join(c.last)));
            c.separators();
            continue;
        }
        if c.eat_word("use") {
            let begin = Span.new(c.last.source, c.last.start, c.last.end);
            let prefix: Array<String> = [];
            use_tree(c, prefix, bindings, errors);
            if errors.len() > 0 { return; }
            if !c.trusted && deprecated(bindings) {
                errors.push(Diagnostic.new("E0109", String.new("`core.weak` imports are no longer supported; use the `weak T` type qualifier"), begin.join(c.last)));
                return;
            }
            if !c.eat(";") { errors.push(c.error("expected ';'")); return; }
            items.push(ModuleDecl.new(attrs, nodes, 0, scope, bindings, String.new(""), hidden, false, children, start.join(c.last)));
            c.separators();
            continue;
        }
        if !c.eat_word("mod") {
            if !unsupported(c, errors) { errors.push(c.error("expected declaration")); }
            return;
        }
        if !valid_name(c, errors) { return; }
        let name = spelling(c.tokens[c.pos]);
        c.bump();
        c.lines();
        let body = !c.eat(";");
        if body {
            if !c.enter() { errors.push(c.nesting_error()); return; }
            if !c.eat("{") { c.leave(); errors.push(c.error("expected '{'")); return; }
            parse_modules(c, children, errors);
            c.leave();
            if errors.len() > 0 { return; }
            if !c.eat("}") { errors.push(c.error("expected '}'")); return; }
        }
        let span = start.join(c.last);
        items.push(ModuleDecl.new(attrs, nodes, 0, scope, bindings, name, hidden, body, children, span));
        c.separators();
    }
}
