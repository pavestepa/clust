use crate.diagnostic.append_name;
use crate.loader.contains;
use crate.modules.copy_path;
use core.string.String;
use crate.cursor.{Cursor, Cell};
use crate.types.{SyntaxNode, ty};
use crate.expressions.{expr, copy_name, copy_node};
use crate.functions.block;
use crate.diagnostic.{Diagnostic, append_number};
use crate.source.Span;
use crate.modules.{valid_name, spelling, is_word};

fn at_span(kind: u8, span: Span): SyntaxNode {
    return SyntaxNode.new(kind, Span.new(span.source, span.start, span.end));
}

fn named(kind: u8, name: String, span: Span): SyntaxNode {
    var node = at_span(kind, span);
    node.names.push(copy_name(name));
    return node;
}

fn binding(name: String, change: bool, value: SyntaxNode, span: Span): SyntaxNode {
    var statement = at_span(32, span);
    var pattern = named(28, name, span);
    if change { statement.flags = 1; pattern.flags = 1; }
    statement.children.push(pattern);
    statement.children.push(value);
    return statement;
}

fn call(name: String, span: Span): SyntaxNode {
    var result = at_span(19, span);
    result.children.push(named(11, name, span));
    return result;
}

fn unique(prefix: str, span: Span): String {
    var name = String.new(prefix);
    append_number(name, span.source);
    name.append("_");
    append_number(name, span.start);
    return name;
}

pub fn find(c: Cursor, name: String): usize {
    var i = c.cells.len();
    while i > c.cell_base {
        i -= 1;
        if c.cells[i].name.equals(name) { return i; }
    }
    return c.cells.len();
}

pub fn truncate(var c: Cursor, length: usize) {
    while c.cells.len() > length { c.cells.pop(); }
}

fn fields(var c: Cursor, prefix: String, types: bool, var paths: Array<String>, var leaves: Array<SyntaxNode>, var errors: Array<Diagnostic>) {
    if !c.enter() { errors.push(c.nesting_error()); return; }
    c.bump();
    var keys: Array<String> = [];
    while true {
        c.lines();
        if !valid_name(c,errors) { return; }
        let key = spelling(c.tokens[c.pos]);
        c.bump();
        if contains(keys,key) { errors.push(c.error("duplicate shared field")); return; }
        var path = copy_name(prefix);
        if path.len() > 0 { path.append("."); }
        path.append_string(key);
        keys.push(key);
        if !c.eat(":") { errors.push(c.error("expected ':'")); return; }
        c.lines();
        if c.at("{") { fields(c,path,types,paths,leaves,errors); }
        else {
            paths.push(path);
            if types {
                if !valid_name(c,errors) { return; }
                leaves.push(named(1,spelling(c.tokens[c.pos]),c.span()));
                c.bump();
            } else { leaves.push(expr(c,0,false,errors)); }
        }
        if errors.len() > 0 { return; }
        c.lines();
        if !c.eat(",") { break; }
        c.lines();
        if c.at("}") { break; }
    }
    if !c.eat("}") { errors.push(c.error("expected '}'")); }
    c.leave();
}

pub fn parameter(var c: Cursor, var param: SyntaxNode, var errors: Array<Diagnostic>) {
    var key = String.new("$shared_");
    if c.at("{") {
        var paths: Array<String> = [];
        var leaves: Array<SyntaxNode> = [];
        fields(c,String.new(""),true,paths,leaves,errors);
        if errors.len() > 0 { return; }
        var i: usize = 0;
        while i < paths.len() {
            key.append("$");
            key.append_string(paths[i]);
            key.append("$");
            key.append_string(leaves[i].names[0]);
            i += 1;
        }
    } else {
        if !valid_name(c,errors) { return; }
        key.append_string(spelling(c.tokens[c.pos]));
        c.bump();
    }
    param.children.push(named(1,key,c.last));
}

fn field_names(shape: String): Array<String> {
    var result: Array<String> = [];
    var i: usize = 8;
    while i < shape.len() && shape.at(i) == 36 {
        i += 1;
        var bytes: Array<u8> = [];
        while i < shape.len() && shape.at(i) != 36 { bytes.push(shape.at(i)); i += 1; }
        var name = String.new("");
        append_name(name,bytes);
        result.push(name);
        i += 1;
        while i < shape.len() && shape.at(i) != 36 { i += 1; }
    }
    return result;
}

pub fn register_parameters(var c: Cursor, var node: SyntaxNode, mode: u8, var errors: Array<Diagnostic>) {
    var i: usize = 0;
    while i < node.children.len() {
        if node.children[i].kind == 27 && node.children[i].children.len() == 2 && shared_type(node.children[i].children[1]) {
            register(c, node.children[i], mode, errors);
            if errors.len() > 0 { return; }
        }
        i += 1;
    }
}

fn register(var c: Cursor, param: SyntaxNode, mode: u8, var errors: Array<Diagnostic>) {
    if param.children[0].kind != 28 { errors.push(c.error("shared parameter requires a name")); return; }
    if (param.flags & 1) != 0 || mode >= 5 { errors.push(c.error("shared parameters require ordinary immutable bindings")); return; }
    var draft = String.new("$draft_");
    append_number(draft, param.span.start);
    c.cells.push(Cell.new(copy_name(param.children[0].names[0]), draft, true, field_names(param.children[1].names[0])));
}

fn publishes(var c: Cursor, name: String): bool {
    let saved = c.mark();
    var depth: usize = 0;
    var published = false;
    while !c.eof() {
        if c.at("}") && depth == 0 { break; }
        if c.at("{") { depth += 1; }
        if c.at("}") { depth -= 1; }
        let same = is_word(c.tokens[c.pos]) && spelling(c.tokens[c.pos]).equals(name);
        c.bump();
        if same && !c.at(".") && !c.at(":") { published = true; break; }
    }
    c.restore(saved);
    return published;
}

fn scalar(c: Cursor): bool {
    if c.word("bool") || c.word("i8") || c.word("i16") || c.word("i32") || c.word("i64") { return true; }
    return c.word("u8") || c.word("u16") || c.word("u32") || c.word("u64");
}

pub fn shared_binding(var c: Cursor, var out: Array<SyntaxNode>, var errors: Array<Diagnostic>): bool {
    if !c.word("let") { return false; }
    let saved = c.mark();
    let start = c.span();
    c.bump();
    if !is_word(c.tokens[c.pos]) { c.restore(saved); return false; }
    let name = spelling(c.tokens[c.pos]);
    c.bump();
    let typed = c.eat(":");
    c.lines();
    if !typed {
        if !c.eat("=") { c.restore(saved); return false; }
        c.lines();
    }
    if !c.eat_word("shared") || c.at("(") || c.at(".") || c.at(";") { c.restore(saved); return false; }
    if find(c, name) < c.cells.len() { errors.push(c.error("duplicate shared binding")); return true; }
    var declared: Array<SyntaxNode> = [];
    if typed {
        let valid = scalar(c);
        declared.push(ty(c, errors));
        if errors.len() > 0 { return true; }
        if !valid || declared[0].names.len() != 1 { errors.push(c.error("local shared requires a scalar type")); return true; }
        if !c.eat("=") { errors.push(c.error("expected '='")); return true; }
        c.lines();
        if !c.eat_word("shared") { errors.push(c.error("expected 'shared'")); return true; }
    }
    c.lines();
    let published = publishes(c, name);
    if !typed && c.at("{") {
        var paths: Array<String> = [];
        var leaves: Array<SyntaxNode> = [];
        fields(c,String.new(""),false,paths,leaves,errors);
        if errors.len() > 0 { return true; }
        var i: usize = 0;
        var shape = String.new("$shared_new_");
        var tuple = SyntaxNode.new(16,start.synthetic(27));
        while i < paths.len() {
            if leaves[i].kind != 10 && leaves[i].kind != 23 {
                errors.push(c.error("shared initializers require integer or bool literals"));
                return true;
            }
            if published {
                shape.append("$");
                shape.append_string(paths[i]);
                shape.append("$");
                if leaves[i].kind == 23 { shape.append("bool"); }
                else {
                    let text = leaves[i].names[0];
                    let n = text.len();
                    if n >= 3 && text.at(n-3) == 117 && text.at(n-2) == 54 && text.at(n-1) == 52 { shape.append("u64"); }
                    else { shape.append("i32"); }
                }
                tuple.children.push(copy_node(leaves[i]));
            } else {
                var field = unique("$shared_",start);
                field.append("_");
                append_number(field,i);
                out.push(binding(field,true,copy_node(leaves[i]),leaves[i].span.synthetic(1)));
            }
            i += 1;
        }
        if !c.eat(";") { errors.push(c.error("expected ';'")); return true; }
        if published {
            var init = call(shape,start);
            init.children.push(tuple);
            out.push(binding(name,false,init,start));
        }
        var first = unique("$shared_",start);
        first.append("_0");
        c.cells.push(Cell.new(name,first,published,paths));
        return true;
    }
    let initial = expr(c, 0, false, errors);
    if errors.len() > 0 { return true; }
    if initial.kind != 10 && initial.kind != 23 {
        errors.push(c.error("shared initializers require integer or bool literals"));
        return true;
    }
    if !c.eat(";") { errors.push(c.error("expected ';'")); return true; }
    var slot = unique("$shared_", start);
    slot.append("_0");
    if published {
        var init = String.new("$shared_new_");
        if typed { init.append_string(declared[0].names[0]); }
        else if initial.kind == 23 { init.append("bool"); }
        else {
            let text = initial.names[0];
            let n = text.len();
            if n >= 3 && text.at(n-3) == 117 && text.at(n-2) == 54 && text.at(n-1) == 52 { init.append("u64"); }
            else { init.append("i32"); }
        }
        var initializer = call(init, start);
        initializer.children.push(initial);
        out.push(binding(name, false, initializer, start));
    } else {
        let site = initial.span.synthetic(1);
        var local = at_span(32, site);
        var pattern = named(28, slot, site);
        pattern.flags = 1;
        local.flags = 1;
        local.children.push(pattern);
        if typed { local.children.push(copy_node(declared[0])); }
        local.children.push(initial);
        out.push(local);
    }
    let empty: Array<String> = [];
    c.cells.push(Cell.new(name, slot, published,empty));
    return true;
}

fn fault(var errors: Array<Diagnostic>, message: str, span: Span) {
    if errors.len() == 0 { errors.push(Diagnostic.new("E0201", String.new(message), Span.new(span.source,span.start,span.end))); }
}

fn field_path(value: SyntaxNode, param: String, var path: String): bool {
    if value.kind == 11 { return value.names[0].equals(param); }
    if value.kind != 18 || !field_path(value.children[0],param,path) { return false; }
    if path.len() > 0 { path.append("."); }
    path.append_string(value.names[0]);
    return true;
}

fn project(value: SyntaxNode, param: String, cell: Cell, var errors: Array<Diagnostic>): SyntaxNode {
    var path = String.new("");
    if !field_path(value,param,path) { fault(errors,"expected shared callback parameter or field",value.span); }
    else if path.len() == 0 && cell.fields.len() == 0 { return named(11,cell.slot,value.span); }
    else {
        var i: usize = 0;
        while i < cell.fields.len() {
            if cell.fields[i].equals(path) {
                if cell.published {
                    var index = String.new("");
                    append_number(index,i);
                    var member = named(18,index,value.span);
                    member.children.push(named(11,cell.slot,value.span.synthetic(29)));
                    return member;
                }
                var bytes: Array<u8> = [];
                var j: usize = 0;
                while j+1 < cell.slot.len() { bytes.push(cell.slot.at(j)); j += 1; }
                var local = String.new("");
                append_name(local,bytes);
                append_number(local,i);
                return named(11,local,value.span);
            }
            i += 1;
        }
        fault(errors,"unknown shared field or unsupported whole record access",value.span);
    }
    return at_span(0,value.span);
}

fn input(value: SyntaxNode, param: String, cell: Cell, var errors: Array<Diagnostic>): SyntaxNode {
    if value.kind == 10 || value.kind == 23 { return copy_node(value); }
    if value.kind == 11 || value.kind == 18 { return project(value,param,cell,errors); }
    if value.kind == 12 || value.kind == 13 || value.kind == 15 {
        var result = at_span(value.kind, value.span);
        if value.names.len() > 0 { result.names.push(copy_name(value.names[0])); }
        var i: usize = 0;
        while i < value.children.len() {
            result.children.push(input(value.children[i], param, cell, errors));
            i += 1;
        }
        return result;
    }
    if value.kind == 19 && value.children[0].kind == 11 && !value.children[0].names[0].equals(param) {
        var pure = call(String.new("$shared_pure"), value.span);
        var invocation = at_span(19, value.span);
        invocation.children.push(copy_node(value.children[0]));
        var index: usize = 1;
        while index < value.children.len() {
            invocation.children.push(input(value.children[index], param, cell, errors));
            index += 1;
        }
        pure.children.push(invocation);
        return pure;
    }
    return project(value,param,cell,errors);
}

fn updates(body: SyntaxNode, param: String, cell: Cell, var target: SyntaxNode, var errors: Array<Diagnostic>) {
    var i: usize = 0;
    while i < body.children.len() && errors.len() == 0 {
        let statement = body.children[i];
        if statement.kind != 31 {
            fault(errors, "shared edit permits only scalar updates and conditions", statement.span);
            return;
        }
        let value = statement.children[0];
        var result = at_span(31, statement.span);
        if value.kind == 14 {
            var assignment = named(14, value.names[0], value.span);
            let place = value.children[0];
            if place.kind != 11 && place.kind != 18 {
                fault(errors, "expected shared callback parameter or field", place.span);
                return;
            }
            assignment.children.push(input(place, param, cell, errors));
            assignment.children.push(input(value.children[1], param, cell, errors));
            result.children.push(assignment);
        } else if value.kind == 37 && value.children.len() == 2 {
            var branch = at_span(37, value.span);
            let condition = value.children[0];
            if condition.kind == 11 && !condition.names[0].equals(param) { branch.children.push(copy_node(condition)); }
            else { branch.children.push(input(condition, param, cell, errors)); }
            var nested = at_span(30, value.children[1].span);
            updates(value.children[1], param, cell, nested, errors);
            branch.children.push(nested);
            result.children.push(branch);
        } else {
            fault(errors, "shared edit permits only scalar updates and conditions", statement.span);
            return;
        }
        target.children.push(result);
        i += 1;
    }
}

fn load(name: String, span: Span): SyntaxNode {
    var read = call(String.new("$shared_load"), span.synthetic(12));
    read.children.push(named(11, name, span.synthetic(11)));
    return read;
}

fn commit_if(name: String, old: String, slot: String, span: Span): SyntaxNode {
    var commit = call(String.new("$shared_commit"), span.synthetic(19));
    commit.children.push(named(11, name, span.synthetic(16)));
    commit.children.push(named(11, old, span.synthetic(17)));
    commit.children.push(named(11, slot, span.synthetic(18)));
    var done = SyntaxNode.new(30, span.synthetic(21));
    done.children.push(SyntaxNode.new(34, span.synthetic(20)));
    var condition = SyntaxNode.new(37, span.synthetic(22));
    condition.children.push(commit);
    condition.children.push(done);
    var statement = SyntaxNode.new(31, span.synthetic(22));
    statement.children.push(condition);
    return statement;
}

fn transaction(name: String, cell: Cell, param: String, span: Span, body: SyntaxNode, var errors: Array<Diagnostic>): SyntaxNode {
    let slot = copy_name(cell.slot);
    var old = String.new("$before_");
    append_number(old, span.start);
    var steps = SyntaxNode.new(30, span.synthetic(24));
    steps.children.push(binding(old, false, load(name, span), span.synthetic(13)));
    steps.children.push(binding(slot, true, named(11, old, span.synthetic(14)), span.synthetic(15)));
    updates(body, param, cell, steps, errors);
    steps.children.push(commit_if(name, old, slot, span));
    var always = SyntaxNode.new(23, span.synthetic(23));
    always.flags = 1;
    var retry = SyntaxNode.new(38, span.synthetic(25));
    retry.children.push(always);
    retry.children.push(steps);
    var statement = SyntaxNode.new(31, span.synthetic(25));
    statement.children.push(retry);
    return statement;
}

pub fn operation(var c: Cursor, index: usize, start: Span, var errors: Array<Diagnostic>): SyntaxNode {
    let name = copy_name(c.cells[index].name);
    let slot = copy_name(c.cells[index].slot);
    let published = c.cells[index].published;
    let cell = Cell.new(copy_name(name),copy_name(slot),published,copy_path(c.cells[index].fields));
    var branch = at_span(39, start);
    if !c.eat(".") { errors.push(c.error("expected '.'")); return branch; }
    let edit = c.eat_word("edit");
    if !edit && !c.eat_word("read") { errors.push(c.error("expected 'read'")); return branch; }
    if !c.eat("(") { errors.push(c.error("expected '('")); return branch; }
    c.lines();
    if !valid_name(c, errors) { return branch; }
    let param = spelling(c.tokens[c.pos]);
    c.bump();
    if !c.eat("=>") { errors.push(c.error("expected '=>'")); return branch; }
    c.lines();
    var body = at_span(30, start);
    if edit {
        let statements = block(c, false, errors);
        if errors.len() > 0 { return branch; }
        if published { body.children.push(transaction(name, cell, param, start, statements, errors)); }
        else { updates(statements, param, cell, body, errors); }
    } else {
        let value = expr(c, 0, true, errors);
        if errors.len() > 0 { return branch; }
        if published { body.children.push(binding(slot, false, load(name, start), start.synthetic(13))); }
        let snapshot = unique("$snapshot_", start);
        body.children.push(binding(snapshot, false, input(value, param, cell, errors), start.synthetic(1)));
        var result = SyntaxNode.new(31, start.synthetic(2));
        result.children.push(named(11, snapshot, start.synthetic(3)));
        body.children.push(result);
    }
    if errors.len() > 0 { return branch; }
    c.lines();
    if !c.eat(")") { errors.push(c.error("expected ')'")); return branch; }
    body.span = start.join(c.last);
    branch.span = start.join(c.last);
    branch.children.push(body);
    return branch;
}

pub fn shared_type(t: SyntaxNode): bool {
    if t.kind != 1 || t.names.len() == 0 { return false; }
    let prefix = "$shared_";
    if t.names[0].len() < prefix.len() { return false; }
    var i: usize = 0;
    while i < prefix.len() {
        if t.names[0].at(i) != prefix[i] { return false; }
        i += 1;
    }
    return true;
}
