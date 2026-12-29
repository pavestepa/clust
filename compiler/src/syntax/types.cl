use crate.expressions.{expr, integer};
use core.string.String;
use crate.cursor.Cursor;
use crate.source.Span;
use crate.diagnostic.Diagnostic;
use crate.modules.{valid_name, spelling, unsupported};

// Kinds 1..3 represent named, tuple and callable types. Generic parameters
// and enum variants use the same recursive storage with distinct tags.
pub class SyntaxNode {
    pub kind: u8;
    pub flags: u8;
    pub span: Span;
    pub names: Array<String>;
    pub children: Array<SyntaxNode>;
    new(kind: u8, span: Span) {
        self.kind = kind;
        self.span = span;
        self.flags = 0;
        let names: Array<String> = [];
        let children: Array<SyntaxNode> = [];
        self.names = names;
        self.children = children;
    }
}

fn primitive(c: Cursor): bool {
    if c.word("i8") || c.word("i16") || c.word("i32") || c.word("i64") || c.word("i128") || c.word("isize") { return true; }
    if c.word("u8") || c.word("u16") || c.word("u32") || c.word("u64") || c.word("u128") || c.word("usize") { return true; }
    return c.word("f32") || c.word("f64") || c.word("bool") || c.word("char") || c.word("str") || c.word("string");
}

pub fn ty(var c: Cursor, var errors: Array<Diagnostic>): SyntaxNode {
    if !c.enter() { errors.push(c.nesting_error()); return SyntaxNode.new(0, c.span()); }
    let result = type_inner(c, errors);
    c.leave();
    return result;
}

fn type_inner(var c: Cursor, var errors: Array<Diagnostic>): SyntaxNode {
    let start = c.span();
    if unsupported(c, errors) { return SyntaxNode.new(0, start); }
    if c.eat_word("extern") {
        let abi = crate.attributes.string(c,errors);
        if errors.len()!=0 { return SyntaxNode.new(0,start); }
        if !abi.equals(String.new("C")) { errors.push(c.error("expected C callback ABI")); return SyntaxNode.new(0,start); }
        var target = ty(c,errors);
        if errors.len()==0 {
            if target.kind!=3 || target.flags!=0 { errors.push(c.error("expected a synchronous C callback signature")); }
            // Unsafe invocation and a distinct, environment-free C ABI.
            target.flags = 17;
            target.span = start.join(c.last);
        }
        return target;
    }
    if c.eat_word("unsafe") {
        var target = ty(c, errors);
        if errors.len() == 0 {
            if target.kind != 3 { errors.push(c.error("unsafe type requires a function signature")); }
            target.flags = target.flags | 1;
            target.span = start.join(c.last);
        }
        return target;
    }
    if mutable_callable(c) {
        c.bump();
        var target = ty(c, errors);
        if errors.len() == 0 {
            if target.kind != 3 { errors.push(c.error("var type requires a callable signature or pointer")); }
            target.flags = target.flags | 4;
            target.span = start.join(c.last);
        }
        return target;
    }
    if c.at("*") || c.word("var") {
        var pointer = SyntaxNode.new(58, Span.new(start.source, start.start, start.end));
        if c.eat_word("var") { pointer.flags = 1; }
        if !c.eat("*") { errors.push(c.error("expected '*'")); return pointer; }
        c.lines();
        pointer.children.push(ty(c, errors));
        pointer.span = start.join(c.last);
        return pointer;
    }
    if c.eat("{") {
        var array = SyntaxNode.new(9, Span.new(start.source, start.start, start.end));
        c.lines();
        array.children.push(ty(c, errors));
        if errors.len() > 0 { return array; }
        if !c.eat(";") { errors.push(c.error("expected ';'")); return array; }
        array.children.push(expr(c, 0, true, errors));
        if errors.len() > 0 { return array; }
        if !c.eat("}") { errors.push(c.error("expected '}'")); }
        array.span = start.join(c.last);
        return array;
    }
    if c.eat("(") { return tuple_type(c, start, errors); }
    var node = SyntaxNode.new(1, Span.new(start.source, start.start, start.end));
    if c.eat("!") {
        node.names.push(String.new("$never"));
    } else if c.eat_word("weak") {
        node.names.push(String.new("$core_weak"));
        node.children.push(ty(c, errors));
    } else {
        let simple = primitive(c);
        while true {
            if !c.word("weak") && !valid_name(c, errors) { return node; }
            node.names.push(spelling(c.tokens[c.pos]));
            c.bump();
            if !c.eat(".") { break; }
        }
        if (!simple || node.names.len() > 1) && c.eat("<") {
            arguments(c, node.children, errors);
        }
    }
    node.span = start.join(c.last);
    return node;
}

fn tuple_type(var c: Cursor, start: Span, var errors: Array<Diagnostic>): SyntaxNode {
    var node = SyntaxNode.new(2, Span.new(start.source, start.start, start.end));
    var mutable = false;
    c.lines();
    while !c.at(")") {
        let change = !pointer_parameter(c) && !mutable_callable(c) && c.eat_word("var");
        var child = ty(c, errors);
        if errors.len() > 0 { return node; }
        c.lines();
        let comma = c.eat(",");
        if !comma && node.children.len() == 0 && c.at(")") {
            let mark = c.mark();
            c.bump();
            if !c.at("=>") {
                if change { errors.push(c.error("var in a type requires a function parameter")); }
                child.span = start.join(c.last);
                return child;
            }
            c.restore(mark);
        }
        if change { child.flags = child.flags | 8; mutable = true; }
        node.children.push(child);
        if !comma { break; }
        c.lines();
    }
    if !c.eat(")") { errors.push(c.error("expected ')'")); return node; }
    if c.eat("=>") {
        node.kind = 3;
        c.lines();
        if c.eat_word("async") { node.flags = 2; c.lines(); }
        if node.flags == 2 && c.at("{") {
            let saved = c.mark();
            var failures: Array<Diagnostic> = [];
            let candidate = ty(c, failures);
            c.lines();
            if failures.len() == 0 && !c.at("}") && implicit_unit(c) {
                node.children.push(candidate);
                node.span = start.join(c.last);
                return node;
            }
            c.restore(saved);
        }
        if node.flags == 2 && implicit_unit(c) {
            node.children.push(SyntaxNode.new(2, Span.new(c.last.source, c.last.start, c.last.end)));
        } else { node.children.push(ty(c, errors)); }
    } else if mutable { errors.push(c.error("var in a type requires a function parameter")); }
    node.span = start.join(c.last);
    return node;
}

fn implicit_unit(c: Cursor): bool {
    if c.at(")") || c.at(",") || c.at(";") || c.at("=") || c.at("{") || c.at("}") { return true; }
    return c.at(">") || c.at(">>") || c.at(">=") || c.at(">>=");
}

pub fn generics(var c: Cursor, var nodes: Array<SyntaxNode>, var errors: Array<Diagnostic>) {
    if !c.eat("<") { return; }
    c.lines();
    var saw_default = false;
    while true {
        let start = c.span();
        let constant = c.eat_word("const");
        if !valid_name(c, errors) { return; }
        var param = SyntaxNode.new(4, Span.new(start.source, start.start, start.end));
        param.names.push(spelling(c.tokens[c.pos]));
        c.bump();
        if constant {
            param.kind = 5;
            if !c.eat(":") { errors.push(c.error("expected ':'")); return; }
            let target = ty(c, errors);
            if errors.len() > 0 { return; }
            if target.kind != 1 || target.names.len() != 1 || !target.names[0].equals(String.new("usize")) {
                errors.push(c.error("const generic parameters must have type usize"));
                return;
            }
            param.children.push(target);
        } else if c.eat(":") {
            while true {
                c.lines();
                param.children.push(ty(c, errors));
                if errors.len() > 0 { return; }
                if !c.eat("&") { break; }
            }
        }
        if c.eat("=") {
            c.lines();
            saw_default = true;
            param.flags = 1;
            if constant { param.children.push(expr(c, 9, true, errors)); }
            else { param.children.push(ty(c, errors)); }
            if errors.len() > 0 { return; }
        } else if saw_default { errors.push(c.error("required generic parameter follows a default")); return; }
        param.span = start.join(c.last);
        nodes.push(param);
        c.lines();
        if !c.eat(",") { break; }
        c.lines();
        if c.at(">") || c.at(">>") { break; }
    }
    if !c.close_angle() { errors.push(c.error("expected '>'")); }
}

pub fn enum_body(var c: Cursor, var nodes: Array<SyntaxNode>, var errors: Array<Diagnostic>) {
    generics(c, nodes, errors);
    if errors.len() > 0 { return; }
    c.lines();
    if !c.eat("{") { errors.push(c.error("expected '{'")); return; }
    c.lines();
    while !c.at("}") {
        let start = c.span();
        if !valid_name(c, errors) { return; }
        var variant = SyntaxNode.new(6, Span.new(start.source, start.start, start.end));
        variant.names.push(spelling(c.tokens[c.pos]));
        c.bump();
        let tuple = c.eat("(");
        if tuple || c.eat("{") {
            variant.kind = if tuple { 7 } else { 8 };
            let close = if tuple { ")" } else { "}" };
            c.lines();
            while !c.at(close) {
                if !tuple {
                    if !valid_name(c, errors) { return; }
                    variant.names.push(spelling(c.tokens[c.pos]));
                    c.bump();
                    if !c.eat(":") { errors.push(c.error("expected ':'")); return; }
                    c.lines();
                }
                variant.children.push(ty(c, errors));
                if errors.len() > 0 { return; }
                c.lines();
                if !c.eat(",") { break; }
                c.lines();
            }
            if !c.eat(close) {
                if tuple { errors.push(c.error("expected ')'")); }
                else { errors.push(c.error("expected '}'")); }
                return;
            }
        }
        variant.span = start.join(c.last);
        nodes.push(variant);
        c.lines();
        if !c.eat(",") { break; }
        c.lines();
    }
    if !c.eat("}") { errors.push(c.error("expected '}'")); }
}

fn arithmetic_name(var c: Cursor): bool {
    if c.eof() || !crate.modules.is_word(c.tokens[c.pos]) { return false; }
    let mark = c.mark();
    c.bump();
    let arithmetic = c.at("+") || c.at("-") || c.at("*") || c.at("/") || c.at("%");
    c.restore(mark);
    return arithmetic;
}

pub fn arguments(var c: Cursor, var args: Array<SyntaxNode>, var errors: Array<Diagnostic>) {
    c.lines();
    if c.at(">") || c.at(">>") {
        errors.push(c.error("generic argument list cannot be empty"));
        return;
    }
    while true {
        if integer(c.tokens[c.pos]) || c.at("-") || arithmetic_name(c) {
            args.push(expr(c, 9, true, errors));
        } else { args.push(ty(c, errors)); }
        if errors.len() > 0 { return; }
        c.lines();
        if !c.eat(",") { break; }
        c.lines();
        if c.at(">") || c.at(">>") { break; }
    }
    if !c.close_angle() { errors.push(c.error("expected '>'")); return; }
}

// A leading var can describe a callable receiver, a pointer or a parameter.
// Look through the balanced signature before deciding which parser owns var.
fn mutable_callable(var c: Cursor): bool {
    if !c.word("var") { return false; }
    let saved = c.mark();
    c.bump();
    var found = false;
    if c.at("(") {
        var depth: usize = 0;
        while !c.eof() {
            if c.eat("(") { depth += 1; }
            else if c.eat(")") {
                depth -= 1;
                if depth == 0 { c.lines(); found = c.at("=>"); break; }
            } else { c.bump(); }
        }
    }
    c.restore(saved);
    return found;
}

fn pointer_parameter(var c: Cursor): bool {
    if !c.word("var") { return false; }
    let saved = c.mark();
    c.bump();
    let pointer = c.at("*");
    c.restore(saved);
    return pointer;
}
