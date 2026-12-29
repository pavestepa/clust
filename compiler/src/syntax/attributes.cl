use core.string.String;
use crate.cursor.Cursor;
use crate.types.SyntaxNode;
use crate.modules.{valid_name, spelling};
use crate.diagnostic.Diagnostic;
use crate.lexer.{Token, TokenKind};
use crate.source.Span;
use crate.functions.function;
use crate.aggregates.end_item;

fn string_value(token: Token): String {
    var text = String.new("");
    match token.kind {
        TokenKind.StringLiteral(value) => { text.append_string(value); },
        _ => { assert(false); },
    };
    return text;
}

pub fn string(var c: Cursor, var errors: Array<Diagnostic>): String {
    let found: bool = match c.tokens[c.pos].kind { TokenKind.StringLiteral(_) => true, _ => false, };
    if !found { errors.push(c.error("expected string literal")); return String.new(""); }
    let text = string_value(c.tokens[c.pos]);
    c.bump();
    return text;
}

pub fn attributes(var c: Cursor, var attrs: Array<SyntaxNode>, var errors: Array<Diagnostic>): bool {
    var seen: u8 = 0;
    while c.eat("[") {
        while true {
            c.lines();
            if !valid_name(c, errors) { return false; }
            let kind: u8 = if c.word("Clone") { 1 } else if c.word("Copy") { 2 } else if c.word("Eq") { 4 } else { 0 };
            c.bump();
            if kind == 0 { errors.push(c.error("unsupported derived interface")); return false; }
            if (seen & kind) != 0 { errors.push(c.error("duplicate derived interface")); return false; }
            seen = seen | kind;
            var attr = SyntaxNode.new(57, Span.new(0,0,0));
            attr.flags = kind;
            attrs.push(attr);
            c.lines();
            if !c.eat(",") { break; }
        }
        if !c.eat("]") { errors.push(c.error("expected ']'")); return false; }
        c.lines();
    }
    while c.eat("#") {
        if !c.eat("[") { errors.push(c.error("expected '['")); return false; }
        if !valid_name(c, errors) { return false; }
        var attr = SyntaxNode.new(57, Span.new(0,0,0));
        if c.eat_word("Copy") {
            var explicit = SyntaxNode.new(57, Span.new(0,0,0));
            explicit.flags = 2;
            attrs.push(explicit);
            attr.flags = 1;
        } else {
            if c.word("link") { attr.flags = 5; }
            else if c.word("repr") { attr.flags = 6; }
            else if c.word("rust") { attr.flags = 7; }
            else if c.word("safety") { attr.flags = 8; }
            else { errors.push(Diagnostic.new("E0108", String.new("unsupported attribute"), c.span())); return false; }
            c.bump();
            if !c.eat("(") { errors.push(c.error("expected '('")); return false; }
            if attr.flags == 6 {
                if !c.eat_word("C") { errors.push(c.error("expected 'C'")); return false; }
            } else {
                attr.names.push(string(c, errors));
                if errors.len() > 0 { return false; }
            }
            if !c.eat(")") { errors.push(c.error("expected ')'")); return false; }
        }
        if !c.eat("]") { errors.push(c.error("expected ']'")); return false; }
        attrs.push(attr);
        c.lines();
    }
    return seen != 0;
}

fn foreign_function(var c: Cursor, signature: bool, var errors: Array<Diagnostic>): SyntaxNode {
    let start = c.span();
    let unsafe_function = c.eat_word("unsafe");
    if !c.eat_word("fn") { errors.push(c.error("expected 'fn'")); return SyntaxNode.new(0, start); }
    if !valid_name(c, errors) { return SyntaxNode.new(0, start); }
    let name = spelling(c.tokens[c.pos]);
    c.bump();
    let mode: u8 = if signature { 6 } else { 5 };
    var result = function(c, start, mode, errors);
    result.flags = result.flags | 16;
    if unsafe_function { result.flags = result.flags | 32; }
    result.names.push(name);
    return result;
}

pub fn foreign(var c: Cursor, hidden: bool, attrs: Array<SyntaxNode>, var nodes: Array<SyntaxNode>, var errors: Array<Diagnostic>): u8 {
    let abi = string(c, errors);
    if errors.len() > 0 { return 0; }
    let rust = abi.equals(String.new("Rust"));
    if !rust && !abi.equals(String.new("C")) { errors.push(c.error("extern ABI must be C or Rust")); return 0; }
    var has_rust = false;
    var i: usize = 0;
    while i < attrs.len() { if attrs[i].flags == 7 { has_rust = true; } i += 1; }
    if rust != has_rust {
        errors.push(c.error("extern Rust requires a rust path attribute; that attribute cannot be used with extern C"));
        return 0;
    }
    c.lines();
    if c.word("fn") || c.word("unsafe") {
        let f = foreign_function(c, false, errors);
        if errors.len() > 0 { return 0; }
        if (hidden || rust) && f.children[f.children.len()-1].kind == 30 {
            errors.push(c.error("foreign exports require pub extern C"));
            return 0;
        }
        nodes.push(f);
        return 16;
    }
    if !c.eat("{") { errors.push(c.error("expected '{'")); return 0; }
    c.separators();
    while !c.at("}") {
        nodes.push(foreign_function(c, true, errors));
        if errors.len() > 0 { return 0; }
        end_item(c, errors);
        if errors.len() > 0 { return 0; }
        c.separators();
    }
    c.bump();
    return 17;
}
