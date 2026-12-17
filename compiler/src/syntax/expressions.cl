use crate.cells.{operation, find};
use crate.iteration.for_loop;
use crate.functions.{block, match_body, function};
use core.string.String;
use crate.cursor.Cursor;
use crate.source.Span;
use crate.diagnostic.Diagnostic;
use crate.modules.{valid_name, spelling, unsupported};
use crate.lexer.{Token, TokenKind};
use crate.types.{SyntaxNode, ty, arguments};

fn precedence(c: Cursor): u8 {
    if c.at("=") || c.at("+=") || c.at("-=") || c.at("*=") || c.at("/=") || c.at("%=") { return 1; }
    if c.at("&=") || c.at("|=") || c.at("^=") || c.at("<<=") || c.at(">>=") { return 1; }
    if c.at("||") { return 2; }
    if c.at("&&") { return 3; }
    if c.at("==") || c.at("!=") || c.at("<") || c.at(">") || c.at("<=") || c.at(">=") { return 4; }
    if c.at("|") { return 5; }
    if c.at("^") { return 6; }
    if c.at("&") { return 7; }
    if c.at("<<") || c.at(">>") { return 8; }
    if c.at("+") || c.at("-") { return 9; }
    if c.at("*") || c.at("/") || c.at("%") { return 10; }
    return 0;
}

fn symbol(token: Token): String {
    var name = String.new("");
    match token.kind {
        TokenKind.Symbol(value) => { name.append(value); },
        _ => { assert(false); },
    };
    return name;
}

pub fn integer(token: Token): bool {
    let found: bool = match token.kind { TokenKind.Integer(_) => true, _ => false, };
    return found;
}

pub fn literal(token: Token, var node: SyntaxNode) {
    var text = String.new("");
    match token.kind {
        TokenKind.Integer(value) => { node.kind = 10; text.append_string(value); },
        TokenKind.Float(value) => { node.kind = 20; text.append_string(value); },
        TokenKind.StringLiteral(value) => { node.kind = 21; text.append_string(value); },
        TokenKind.Character(value) => { node.kind = 22; text.push(value); },
        _ => { return; },
    };
    node.names.push(text);
}

fn prefix(var c: Cursor, soft: bool, before_body: bool, var errors: Array<Diagnostic>): SyntaxNode {
    let start = c.span();
    var node = SyntaxNode.new(0, Span.new(start.source, start.start, start.end));
    if unsupported(c, errors) { return node; }
    if c.eat_word("fn") {
        errors.push(Diagnostic.new("E0109", String.new("`fn(...)` closures are no longer supported; use `(x: T) => R { ... }`"), start));
        return node;
    }
    let change = c.eat_word("var");
    if c.at("(") && lambda_signature(c) {
        var closure = function(c, start, 4, errors);
        if change { closure.flags = closure.flags | 2; }
        return closure;
    }
    if change { errors.push(c.error("var expression requires a typed lambda")); return node; }
    literal(c.tokens[c.pos], node);
    if node.kind != 0 { c.bump(); return node; }
    if c.word("true") || c.word("false") {
        node.kind = 23;
        if c.word("true") { node.flags = 1; }
        c.bump();
        return node;
    }
    if !c.trusted && c.at("&") { errors.push(c.error("raw pointers are unavailable in Clust applications")); return node; }
    if !c.trusted && c.at("*") {
        errors.push(Diagnostic.new("E0109", String.new("`ref` and `*` are not part of Clust: use the value directly, a `var` parameter, or shared state"), start));
        return node;
    }
    if c.eat_word("for") { return for_loop(c, start, errors); }
    if c.eat_word("match") {
        match_body(c, node, errors);
        node.span = start.join(c.last);
        return node;
    }
    if c.word("if") || c.word("while") || c.word("loop") {
        let condition = c.word("if");
        let infinite = c.word("loop");
        c.bump();
        node.kind = if condition { 37 } else { 38 };
        if infinite {
            var always = SyntaxNode.new(23, Span.new(start.source, start.start, start.end));
            always.flags = 1;
            node.children.push(always);
        } else {
            if c.word("let") {
                if condition { errors.push(Diagnostic.new("E0107", String.new("if let is not supported; use match"), c.span())); }
                else { errors.push(Diagnostic.new("E0107", String.new("while let is not supported; use match"), c.span())); }
                return node;
            }
            node.children.push(condition_expr(c, errors));
        }
        if errors.len() > 0 { return node; }
        node.children.push(block(c, condition, errors));
        if condition && errors.len() == 0 {
            let mark = c.mark();
            c.lines();
            if c.eat_word("else") {
                c.lines();
                if c.word("if") { node.children.push(parse_expr(c,0,false,before_body,errors)); }
                else {
                    var branch = SyntaxNode.new(39, c.span());
                    branch.children.push(block(c, true, errors));
                    branch.span = branch.span.join(c.last);
                    node.children.push(branch);
                }
            } else { c.restore(mark); }
        }
    } else if c.at("-") || c.at("!") || c.at("*") || c.at("&") {
        node.kind = 12;
        let address = c.at("&");
        var operator = symbol(c.tokens[c.pos]);
        c.bump();
        if address && c.eat_word("var") { operator.append("var"); }
        node.names.push(operator);
        c.lines();
        node.children.push(parse_expr(c, 12, soft, before_body, errors));
    } else if c.eat("(") {
        c.lines();
        node.kind = 16;
        if !c.eat(")") {
            node.children.push(expr(c, 0, true, errors));
            if errors.len() > 0 { return node; }
            if c.eat(",") { expression_list(c, ")", node.children, errors); }
            else {
                node.kind = 15;
                if !c.eat(")") { errors.push(c.error("expected ')'")); }
            }
        }
    } else if c.eat("[") {
        node.kind = 17;
        expression_list(c, "]", node.children, errors);
    } else if c.eat("{") {
        node.kind = 17;
        expression_list(c, "}", node.children, errors);
    } else if c.eat_word("new") {
        errors.push(c.error("use Type.new(...) to construct a class"));
    } else {
        node.kind = 11;
        if c.eat_word("self") { node.names.push(String.new("this")); }
        else {
            if !valid_name(c, errors) { return node; }
            let name = spelling(c.tokens[c.pos]);
            c.bump();
            let index = find(c, name);
            if index < c.cells.len() && (!c.cells[index].published || c.at(".")) {
                return operation(c, index, start, errors);
            }
            node.names.push(name);
        }
    }
    node.span = start.join(c.last);
    return node;
}

fn expression_list(var c: Cursor, close: str, var nodes: Array<SyntaxNode>, var errors: Array<Diagnostic>) {
    c.lines();
    while !c.at(close) {
        nodes.push(expr(c, 0, true, errors));
        if errors.len() > 0 { return; }
        c.lines();
        if !c.eat(",") { break; }
        c.lines();
    }
    if !c.eat(close) {
        var message = String.new("expected '");
        message.append(close);
        message.append("'");
        errors.push(Diagnostic.new("E0200", message, c.span()));
    }
}

pub fn expr(var c: Cursor, minimum: u8, soft: bool, var errors: Array<Diagnostic>): SyntaxNode {
    return parse_expr(c,minimum,soft,false,errors);
}

pub fn condition_expr(var c: Cursor, var errors: Array<Diagnostic>): SyntaxNode {
    return parse_expr(c,0,false,true,errors);
}

fn parse_expr(var c: Cursor, minimum: u8, soft: bool, before_body: bool, var errors: Array<Diagnostic>): SyntaxNode {
    if !c.enter() { errors.push(c.nesting_error()); return SyntaxNode.new(0, c.span()); }
    let result = expression(c, minimum, soft, before_body, errors);
    c.leave();
    return result;
}

fn expression(var c: Cursor, minimum: u8, soft: bool, before_body: bool, var errors: Array<Diagnostic>): SyntaxNode {
    if soft { c.lines(); }
    let start = c.span();
    var left = prefix(c, soft, before_body, errors);
    var operations: usize = 0;
    var comparison = false;
    while errors.len() == 0 {
        operations += 1;
        if operations > 512 {
            errors.push(Diagnostic.new("E0201", String.new("expression chain limit exceeded"), c.span()));
            break;
        }
        if soft { c.lines(); }
        else if c.newline() {
            let mark = c.mark();
            c.lines();
            if !c.at(".") && !c.at(".*") { c.restore(mark); break; }
        }
        if c.eat(".*") { errors.push(c.error("raw pointers are unavailable in Clust applications")); break; }
        if c.at("?") || c.at("...") || c.at("..") || c.at("..=") {
            unsupported(c, errors);
            break;
        }
        if c.at("<") && (left.kind == 11 || left.kind == 18) {
            let mark = c.mark();
            c.bump();
            var failures: Array<Diagnostic> = [];
            var specialized = SyntaxNode.new(49, Span.new(start.source, start.start, start.end));
            arguments(c, specialized.children, failures);
            let accepted = (!before_body && c.at("{")) || c.at("(") || c.at(".") || c.eof() || c.newline() || c.at(")") || c.at("]") || c.at("}") || c.at(",") || c.at(";");
            if failures.len() == 0 && accepted {
                specialized.span = start.join(c.last);
                specialized.children.push(left);
                if c.eat("(") {
                    var call = SyntaxNode.new(50, Span.new(start.source, start.start, start.end));
                    expression_list(c, ")", call.children, errors);
                    call.span = start.join(c.last);
                    specialized.span = start.join(c.last);
                    call.children.push(specialized);
                    left = call;
                } else { left = specialized; }
                comparison = false;
                continue;
            }
            c.restore(mark);
        }
        if !before_body && c.at("{") {
            var target = SyntaxNode.new(1, Span.new(left.span.source,left.span.start,left.span.end));
            if type_path(left,target) {
                c.bump();
                c.lines();
                var record = SyntaxNode.new(59, Span.new(start.source,start.start,start.end));
                record.children.push(target);
                while !c.at("}") {
                    if !valid_name(c,errors) { return record; }
                    let name = spelling(c.tokens[c.pos]);
                    let field = c.span();
                    c.bump();
                    if c.eat(":") { record.children.push(expr(c,0,true,errors)); }
                    else {
                        var local = SyntaxNode.new(11,field);
                        local.names.push(copy_name(name));
                        record.children.push(local);
                    }
                    if errors.len() > 0 { return record; }
                    record.names.push(name);
                    c.lines();
                    if !c.eat(",") { break; }
                    c.lines();
                }
                if !c.eat("}") { errors.push(c.error("expected '}'")); return record; }
                record.span = start.join(c.last);
                left = record;
                continue;
            }
        }
        let level = precedence(c);
        let cast = minimum <= 11 && c.word("as");
        let postfix = c.at(".") || c.at("(") || c.at("[");
        if !postfix && !cast && (level == 0 || level < minimum) { break; }
        if comparison && level == 4 { errors.push(c.error("comparison chains require parentheses")); break; }
        comparison = level == 4;
        var parent = SyntaxNode.new(13, Span.new(start.source, start.start, start.end));
        parent.children.push(left);
        if c.eat(".") {
            c.lines();
            parent.kind = 18;
            if integer(c.tokens[c.pos]) {
                var field = SyntaxNode.new(0, c.span());
                literal(c.tokens[c.pos], field);
                parent.names = field.names;
            } else {
                if !c.word("new") && !valid_name(c, errors) { return parent; }
                parent.names.push(spelling(c.tokens[c.pos]));
            }
            c.bump();
        } else if c.eat("(") {
            if parent.children[0].kind == 18 && parent.children[0].names[0].equals(String.new("new")) {
                let base = parent.children[0].children[0];
                if base.kind != 11 || !base.names[0].equals(String.new("super")) {
                    var constructed = SyntaxNode.new(56, Span.new(start.source, start.start, start.end));
                    var target = SyntaxNode.new(1, Span.new(base.span.source, base.span.start, base.span.end));
                    let valid = type_path(base, target);
                    constructed.children.push(target);
                    expression_list(c, ")", constructed.children, errors);
                    if errors.len() == 0 && !valid { errors.push(c.error("constructor requires a class name")); }
                    constructed.span = start.join(c.last);
                    left = constructed;
                    continue;
                }
            }
            parent.kind = 19;
            expression_list(c, ")", parent.children, errors);
        } else if c.eat("[") {
            parent.kind = 24;
            parent.children.push(expr(c, 0, true, errors));
            if errors.len() == 0 && !c.eat("]") { errors.push(c.error("expected ']'")); }
        } else if cast {
            c.bump();
            c.lines();
            parent.kind = 25;
            parent.children.push(ty(c, errors));
        } else {
            if level == 1 { parent.kind = 14; }
            parent.names.push(symbol(c.tokens[c.pos]));
            c.bump();
            c.lines();
            let next: u8 = if level == 1 { 1 } else { level + 1 };
            parent.children.push(parse_expr(c, next, soft, before_body, errors));
        }
        parent.span = start.join(c.last);
        left = parent;
    }
    return left;
}

pub fn lambda_signature(var c: Cursor): bool {
    let saved = c.mark();
    var depth: usize = 0;
    var typed = false;
    var empty = true;
    var lambda = false;
    while !c.eof() {
        if c.eat("(") { depth += 1; continue; }
        if c.eat(")") {
            depth -= 1;
            if depth == 0 {
                c.lines();
                lambda = (empty || typed) && c.at("=>");
                break;
            }
            continue;
        }
        if c.at(":") && depth == 1 { typed = true; }
        else if !c.newline() { empty = false; }
        c.bump();
    }
    c.restore(saved);
    return lambda;
}

pub fn copy_name(name: String): String {
    var copy = String.new("");
    copy.append_string(name);
    return copy;
}

pub fn copy_node(source: SyntaxNode): SyntaxNode {
    var result = SyntaxNode.new(source.kind, Span.new(source.span.source, source.span.start, source.span.end));
    result.flags = source.flags;
    var i: usize = 0;
    while i < source.names.len() { result.names.push(copy_name(source.names[i])); i += 1; }
    i = 0;
    while i < source.children.len() { result.children.push(copy_node(source.children[i])); i += 1; }
    return result;
}

fn type_path(value: SyntaxNode, var target: SyntaxNode): bool {
    if value.kind == 11 {
        target.names.push(copy_name(value.names[0]));
        return true;
    }
    if value.kind == 18 {
        if !type_path(value.children[0], target) { return false; }
        target.names.push(copy_name(value.names[0]));
        return true;
    }
    if value.kind == 49 {
        if !type_path(value.children[value.children.len() - 1], target) { return false; }
        var arguments: Array<SyntaxNode> = [];
        var i: usize = 0;
        while i + 1 < value.children.len() { arguments.push(copy_node(value.children[i])); i += 1; }
        target.children = arguments;
        return true;
    }
    return false;
}
