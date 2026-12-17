use crate.cells.{parameter, truncate, shared_binding, register_parameters};
use core.string.String;
use crate.cursor.Cursor;
use crate.diagnostic.Diagnostic;
use crate.source.Span;
use crate.modules.{valid_name, spelling, unsupported};
use crate.types.{SyntaxNode, ty, generics};
use crate.expressions.{condition_expr, expr, literal};

pub fn pattern(var c: Cursor, var errors: Array<Diagnostic>): SyntaxNode {
    if !c.enter() { errors.push(c.nesting_error()); return SyntaxNode.new(0, c.span()); }
    let result = pattern_inner(c, errors);
    c.leave();
    return result;
}

fn pattern_inner(var c: Cursor, var errors: Array<Diagnostic>): SyntaxNode {
    let start = c.span();
    var node = SyntaxNode.new(28, Span.new(start.source, start.start, start.end));
    if c.eat("..") { node.kind = 42; return node; }
    let tuple = c.eat("(");
    if tuple || c.eat("{") {
        node.kind = if tuple { 40 } else { 41 };
        let close = if tuple { ")" } else { "}" };
        c.lines();
        var rest = false;
        while !c.at(close) {
            let item = pattern(c, errors);
            if errors.len() > 0 { return node; }
            if item.kind == 42 {
                if rest { errors.push(c.error("only one rest pattern is allowed per level")); return node; }
                rest = true;
            }
            node.children.push(item);
            c.lines();
            if !c.eat(",") { break; }
            c.lines();
        }
        if !c.eat(close) {
            if tuple { errors.push(c.error("expected ')'")); }
            else { errors.push(c.error("expected '}'")); }
        }
    } else {
        let negative = c.eat("-");
        var value = SyntaxNode.new(0, c.span());
        literal(c.tokens[c.pos], value);
        if c.word("true") || c.word("false") {
            value.kind = 23;
            if c.word("true") { value.flags = 1; }
        }
        if value.kind != 0 {
            c.bump();
            if negative && value.kind != 10 && value.kind != 20 {
                errors.push(c.error("only numeric patterns can be negated"));
            }
            node.kind = 51;
            if negative { node.flags = 1; }
            node.span = start.join(c.last);
            value.span = start.join(c.last);
            node.children.push(value);
            return node;
        }
        if negative { errors.push(c.error("expected numeric literal after '-' in pattern")); return node; }
        let by_ref = c.eat_word("ref");
        if by_ref && !c.trusted {
            errors.push(Diagnostic.new("E0109", String.new("`ref` and `*` are not part of Clust: use the value directly, a `var` parameter, or shared state"), start));
            return node;
        }
        if c.eat_word("var") { node.flags = 1; }
        if by_ref { node.flags = node.flags | 2; }
        if !c.word("weak") && !valid_name(c, errors) { return node; }
        if c.eat_word("_") {
            if node.flags != 0 { errors.push(c.error("wildcard cannot have binding modifiers")); }
            node.kind = 29;
        } else {
            node.names.push(spelling(c.tokens[c.pos]));
            c.bump();
            while c.eat(".") {
                if !c.word("weak") && !valid_name(c, errors) { return node; }
                node.names.push(spelling(c.tokens[c.pos]));
                c.bump();
            }
            if node.names.len() > 1 || c.at("(") || c.at("{") { variant_fields(c, node, errors); }
        }
    }
    node.span = start.join(c.last);
    return node;
}

// Modes: free function, method, interface method, constructor, lambda.
pub fn function(var c: Cursor, start: Span, mode: u8, var errors: Array<Diagnostic>): SyntaxNode {
    let checkpoint = c.cells.len();
    let base = c.cell_base;
    if mode == 4 { c.cell_base = checkpoint; }
    let result = function_inner(c, start, mode, errors);
    truncate(c, checkpoint);
    c.cell_base = base;
    return result;
}

fn function_inner(var c: Cursor, start: Span, mode: u8, var errors: Array<Diagnostic>): SyntaxNode {
    var node = SyntaxNode.new(26, Span.new(start.source, start.start, start.end));
    if mode != 3 && mode != 4 { generics(c, node.children, errors); }
    if errors.len() == 0 && mode >= 5 && node.children.len() > 0 {
        errors.push(c.error("C functions cannot be generic"));
    }
    var first = true;
    if errors.len() > 0 { return node; }
    if !c.eat("(") { errors.push(c.error("expected '('")); return node; }
    c.lines();
    while !c.at(")") {
        if unsupported(c, errors) { return node; }
        let begin = c.span();
        var param = SyntaxNode.new(27, Span.new(begin.source, begin.start, begin.end));
        if c.eat_word("var") { param.flags = 1; }
        if c.eat_word("self") {
            if !first || (mode != 1 && mode != 2) {
                errors.push(c.error("receiver must be the first parameter of a method"));
                return node;
            }
            param.flags = param.flags | 2;
            var receiver = SyntaxNode.new(28, Span.new(c.last.source, c.last.start, c.last.end));
            receiver.names.push(String.new("this"));
            receiver.flags = param.flags;
            param.children.push(receiver);
        } else {
            param.children.push(pattern(c, errors));
            if errors.len() > 0 { return node; }
            if !c.eat(":") { errors.push(c.error("expected ':'")); return node; }
            c.lines();
            if c.eat_word("shared") { parameter(c, param, errors); }
            else { param.children.push(ty(c, errors)); }
            if errors.len() > 0 { return node; }
        }
        first = false;
        param.span = begin.join(c.last);
        node.children.push(param);
        c.lines();
        if !c.eat(",") { break; }
        c.lines();
    }
    if !c.eat(")") { errors.push(c.error("expected ')'")); return node; }
    if mode == 3 {
        node.kind = 52;
        c.in_constructor = true;
        node.children.push(block(c, false, errors));
        c.in_constructor = false;
        node.span = start.join(c.last);
        return node;
    }
    if mode == 4 {
        node.kind = 53;
        c.lines();
        if !c.eat("=>") { errors.push(c.error("expected '=>'")); return node; }
    }
    let colon = mode == 4 || c.eat(":");
    if !colon && c.eat("->") {
        errors.push(Diagnostic.new("E0109", String.new("use `: T` for result types; `->` is no longer supported"), Span.new(c.last.source, c.last.start, c.last.end)));
        return node;
    }
    if colon { c.lines(); }
    let effect = colon && c.eat_word("async");
    if effect { node.flags = 1; c.lines(); }
    if effect && mode >= 5 { errors.push(c.error("foreign functions cannot have an async effect")); return node; }
    if (effect || mode == 4) && c.at("{") {
        let saved = c.mark();
        var failures: Array<Diagnostic> = [];
        let candidate = ty(c, failures);
        c.lines();
        if failures.len() == 0 && (c.at("{") || (mode == 2 && c.at(";"))) { node.children.push(candidate); }
        else {
            c.restore(saved);
            node.children.push(SyntaxNode.new(2, Span.new(c.last.source, c.last.start, c.last.end)));
        }
    } else if colon && !(effect && (c.at(";") || c.at("}"))) {
        node.children.push(ty(c, errors));
    } else { node.children.push(SyntaxNode.new(2, Span.new(c.last.source, c.last.start, c.last.end))); }
    if errors.len() == 0 && mode != 6 && ((mode != 2 && mode != 5) || c.at("{")) {
        register_parameters(c, node, mode, errors);
        if errors.len() > 0 { return node; }
        let saved = c.in_constructor;
        c.in_constructor = false;
        node.children.push(block(c, false, errors));
        c.in_constructor = saved;
    }
    node.span = start.join(c.last);
    return node;
}

pub fn block(var c: Cursor, tail: bool, var errors: Array<Diagnostic>): SyntaxNode {
    let empty: Array<SyntaxNode> = [];
    return seeded_block(c, tail, empty, errors);
}

pub fn seeded_block(var c: Cursor, tail: bool, initial: Array<SyntaxNode>, var errors: Array<Diagnostic>): SyntaxNode {
    if !c.enter() { errors.push(c.nesting_error()); return SyntaxNode.new(0, c.span()); }
    c.lines();
    let start = c.span();
    var node = SyntaxNode.new(30, Span.new(start.source, start.start, start.end));
    node.children = initial;
    let checkpoint = c.cells.len();
    if !c.eat("{") { errors.push(c.error("expected '{'")); }
    else {
        c.separators();
        while errors.len() == 0 && !c.at("}") {
            if c.eof() { errors.push(c.error("unterminated block")); break; }
            if !shared_binding(c, node.children, errors) { node.children.push(statement(c, tail, errors)); }
            c.separators();
        }
        if errors.len() == 0 { c.bump(); }
    }
    truncate(c, checkpoint);
    c.leave();
    node.span = start.join(c.last);
    return node;
}

fn statement(var c: Cursor, tail: bool, var errors: Array<Diagnostic>): SyntaxNode {
    let start = c.span();
    var node = SyntaxNode.new(31, Span.new(start.source, start.start, start.end));
    if unsupported(c, errors) { return node; }
    var terminated = false;
    if c.word("let") || c.word("var") {
        node.kind = 32;
        if c.word("var") { node.flags = 1; }
        c.bump();
        let name = pattern(c, errors);
        if errors.len() > 0 { return node; }
        if node.flags == 1 && c.eat(";") {
            if name.kind != 28 || name.flags != 0 { errors.push(c.error("owner promotion requires a single binding name")); }
            node.kind = 43;
            node.flags = 0;
            node.children.push(name);
            terminated = true;
        } else {
            node.children.push(name);
            if c.eat(":") {
                c.lines();
                node.children.push(ty(c, errors));
                if errors.len() > 0 { return node; }
            }
            if !c.eat("=") { errors.push(c.error("expected '='")); return node; }
            c.lines();
            node.children.push(expr(c, 0, false, errors));
        }
    } else if c.eat_word("return") {
        if c.in_constructor { errors.push(c.error("constructors cannot return early")); return node; }
        node.kind = 33;
        if !c.newline() && !c.at(";") && !c.at("}") && !c.eof() { node.children.push(expr(c, 0, false, errors)); }
    } else if c.eat_word("break") { node.kind = 34; }
    else if c.eat_word("continue") { node.kind = 35; }
    else if c.eat_word("unsafe") {
        if !c.eat("*") { errors.push(c.error("use unsafe* { ... } for raw pointer operations")); return node; }
        node.kind = 36;
        node.children.push(block(c, false, errors));
        terminated = true;
    } else {
        let value = expr(c, 0, false, errors);
        terminated = value.kind == 37 || value.kind == 38 || value.kind == 39 || value.kind == 44;
        node.children.push(value);
        if !terminated && tail {
            let mark = c.mark();
            c.lines();
            if c.at("}") { terminated = true; }
            else { c.restore(mark); }
        }
    }
    if errors.len() == 0 && !terminated && !c.eat(";") { errors.push(c.error("expected ';'")); }
    node.span = start.join(c.last);
    return node;
}

fn variant_fields(var c: Cursor, var node: SyntaxNode, var errors: Array<Diagnostic>) {
    if node.flags != 0 { errors.push(c.error("put binding modifiers on payload bindings")); return; }
    node.kind = 46;
    if c.eat("(") {
        node.kind = 47;
        c.lines();
        var rest = false;
        while !c.at(")") {
            let item = pattern(c, errors);
            if errors.len() > 0 { return; }
            if item.kind == 42 {
                if rest { errors.push(c.error("only one rest pattern is allowed per level")); return; }
                rest = true;
            }
            node.children.push(item);
            c.lines();
            if !c.eat(",") { break; }
            c.lines();
        }
        if !c.eat(")") { errors.push(c.error("expected ')'")); }
    } else if c.eat("{") {
        node.kind = 48;
        c.lines();
        while !c.at("}") {
            if c.eat("..") {
                if node.flags != 0 { errors.push(c.error("duplicate rest pattern")); return; }
                node.flags = 1;
            } else {
                let start = c.span();
                if c.eat_word("ref") {
                    errors.push(Diagnostic.new("E0109", String.new("`ref` and `*` are not part of Clust: use the value directly, a `var` parameter, or shared state"), start));
                    return;
                }
                let change = c.eat_word("var");
                if !valid_name(c, errors) { return; }
                node.names.push(spelling(c.tokens[c.pos]));
                let index = c.pos;
                c.bump();
                if c.eat(":") {
                    if change { errors.push(c.error("put modifiers after ':' in a renamed field pattern")); return; }
                    node.children.push(pattern(c, errors));
                    if errors.len() > 0 { return; }
                } else {
                    var child = SyntaxNode.new(28, start.join(c.last));
                    if change { child.flags = 1; }
                    child.names.push(spelling(c.tokens[index]));
                    node.children.push(child);
                }
            }
            c.lines();
            if !c.eat(",") { break; }
            c.lines();
        }
        if !c.eat("}") { errors.push(c.error("expected '}'")); }
    }
}

pub fn match_body(var c: Cursor, var node: SyntaxNode, var errors: Array<Diagnostic>) {
    node.kind = 44;
    node.children.push(condition_expr(c, errors));
    if errors.len() > 0 { return; }
    c.lines();
    if !c.eat("{") { errors.push(c.error("expected '{'")); return; }
    c.lines();
    while !c.at("}") {
        let start = c.span();
        var arm = SyntaxNode.new(45, Span.new(start.source, start.start, start.end));
        arm.children.push(pattern(c, errors));
        if errors.len() > 0 { return; }
        if c.eat_word("if") {
            arm.children.push(condition_expr(c, errors));
            if errors.len() > 0 { return; }
        }
        if !c.eat("=>") { errors.push(c.error("expected '=>'")); return; }
        c.lines();
        if c.at("{") {
            var branch = SyntaxNode.new(39, c.span());
            branch.children.push(block(c, true, errors));
            branch.span = branch.span.join(c.last);
            arm.children.push(branch);
        } else { arm.children.push(expr(c, 0, false, errors)); }
        if errors.len() > 0 { return; }
        arm.span = start.join(c.last);
        node.children.push(arm);
        c.lines();
        if !c.eat(",") { break; }
        c.lines();
    }
    if !c.eat("}") { errors.push(c.error("expected '}'")); }
}
