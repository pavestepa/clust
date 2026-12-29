use core.string.String;
use crate.cursor.Cursor;
use crate.diagnostic.Diagnostic;
use crate.source.Span;
use crate.modules.{valid_name, spelling, unsupported, is_word};
use crate.types.{SyntaxNode, ty, generics};
use crate.functions.{block, function};
use crate.expressions.expr;

pub fn end_item(var c: Cursor, var errors: Array<Diagnostic>) {
    if c.eat(";") || c.newline() { c.lines(); return; }
    if c.at("}") || c.eof() { return; }
    if c.at("=>") { errors.push(Diagnostic.new("E0104", String.new("lambda syntax is not supported; use a named function"), c.span())); }
    else { errors.push(c.error("expected ';', newline, or end of body")); }
}

fn bare_method(var c: Cursor): bool {
    if !is_word(c.tokens[c.pos]) || c.word("new") || c.word("drop") { return false; }
    let saved = c.mark();
    c.bump();
    let callable = c.at("(") || c.at("<");
    c.restore(saved);
    return callable;
}

fn method(var c: Cursor, signature: bool, hidden: bool, var nodes: Array<SyntaxNode>, var errors: Array<Diagnostic>) {
    let start = c.span();
    if c.eat_word("unsafe") { errors.push(c.error("unsafe declarations require a free function")); return; }
    if c.eat_word("fn") && (c.word("new") || c.word("drop")) {
        errors.push(c.error("new and drop must omit fn"));
        return;
    }
    if !valid_name(c, errors) { return; }
    let name = spelling(c.tokens[c.pos]);
    c.bump();
    let mode: u8 = if signature { 2 } else { 1 };
    var result = function(c, start, mode, errors);
    if errors.len() > 0 { return; }
    result.names.push(name);
    if hidden { result.flags = result.flags | 4; }
    else if !signature {
        var i: usize = 0;
        while i < result.children.len() && (result.children[i].kind == 4 || result.children[i].kind == 5) { i += 1; }
        if i < result.children.len() && result.children[i].kind == 27 && (result.children[i].flags & 2) != 0 {
            result.flags = result.flags | 8;
        }
    }
    nodes.push(result);
    if signature { end_item(c, errors); }
}

pub fn aggregate(var c: Cursor, signature: bool, record: bool, var nodes: Array<SyntaxNode>, var errors: Array<Diagnostic>) {
    generics(c, nodes, errors);
    if errors.len() > 0 { return; }
    if !signature && c.eat(":") {
        while true {
            c.lines();
            nodes.push(ty(c, errors));
            if errors.len() > 0 { return; }
            if !c.eat(",") { break; }
        }
    }
    c.lines();
    if !c.eat("{") { errors.push(c.error("expected '{'")); return; }
    c.separators();
    var constructors: usize = 0;
    while !c.at("}") {
        if signature {
            method(c, true, false, nodes, errors);
        } else {
            if unsupported(c, errors) { return; }
            let start = c.span();
            let hidden = !c.eat_word("pub");
            if unsupported(c, errors) { return; }
            if c.word("unsafe") { errors.push(c.error("methods cannot be unsafe")); return; }
            if bare_method(c) || c.word("fn") { method(c, false, hidden, nodes, errors); }
            else if c.eat_word("new") {
                nodes.push(function(c, start, 3, errors));
                constructors += 1;
            } else if c.eat_word("drop") {
                if !c.eat("(") { errors.push(c.error("expected '('")); return; }
                if !c.eat(")") { errors.push(c.error("expected ')'")); return; }
                nodes.push(block(c, false, errors));
            } else {
                var field = SyntaxNode.new(54, Span.new(start.source, start.start, start.end));
                let constant = c.eat_word("const");
                if constant { field.kind = 55; }
                else {
                    if hidden { field.flags = 1; }
                    if c.eat_word("weak") { field.flags = field.flags | 2; }
                }
                if !valid_name(c, errors) { return; }
                field.names.push(spelling(c.tokens[c.pos]));
                c.bump();
                if !c.eat(":") { errors.push(c.error("expected ':'")); return; }
                c.lines();
                field.children.push(ty(c, errors));
                if errors.len() > 0 { return; }
                if constant {
                    if !c.eat("=") { errors.push(c.error("expected '='")); return; }
                    c.lines();
                    field.children.push(expr(c, 0, false, errors));
                    if errors.len() > 0 { return; }
                }
                if constant || !c.eat(",") { end_item(c, errors); }
                field.span = start.join(c.last);
                nodes.push(field);
            }
        }
        if errors.len() > 0 { return; }
        c.separators();
    }
    c.bump();
    if record {
        if nodes.len()==0 { errors.push(c.error("repr(C) requires at least one field")); return; }
        var i: usize = 0;
        while i<nodes.len() {
            if nodes[i].kind!=54 || (nodes[i].flags & 2)!=0 { errors.push(c.error("repr(C) structs contain only plain data fields")); return; }
            i += 1;
        }
        return;
    }
    if !signature && constructors != 1 { errors.push(c.error("a class requires exactly one explicit new constructor")); }
}
