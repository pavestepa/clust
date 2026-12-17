use core.string.String;
use crate.cursor.Cursor;
use crate.source.Span;
use crate.diagnostic.{Diagnostic, append_number};
use crate.types.SyntaxNode;
use crate.functions.{pattern, seeded_block};
use crate.expressions.condition_expr;

fn named(kind: u8, start: Span, role: usize, suffix: str): SyntaxNode {
    var node = SyntaxNode.new(kind, start.synthetic(role));
    var name = String.new("$iteration$");
    append_number(name, start.source);
    name.append("$");
    append_number(name, start.start);
    name.append(suffix);
    node.names.push(name);
    return node;
}

fn member_call(start: Span, role: usize, method: str): SyntaxNode {
    var member = SyntaxNode.new(18, start.synthetic(role + 2));
    member.names.push(String.new(method));
    member.children.push(named(11, start, role + 1, ""));
    var call = SyntaxNode.new(19, start.synthetic(role));
    call.children.push(member);
    return call;
}

fn prelude(start: Span, element: SyntaxNode): Array<SyntaxNode> {
    var statements: Array<SyntaxNode> = [];
    var current = SyntaxNode.new(32, start.synthetic(11));
    current.children.push(named(28, start, 11, "$current"));
    current.children.push(named(11, start, 10, "$index"));
    statements.push(current);

    var increment = SyntaxNode.new(14, start.synthetic(14));
    increment.names.push(String.new("+="));
    increment.children.push(named(11, start, 12, "$index"));
    var one = SyntaxNode.new(10, start.synthetic(13));
    one.names.push(String.new("1"));
    increment.children.push(one);
    var advance = SyntaxNode.new(31, start.synthetic(14));
    advance.children.push(increment);
    statements.push(advance);

    var item = SyntaxNode.new(32, start.synthetic(19));
    item.children.push(element);
    var at = member_call(start, 16, "at");
    at.children.push(named(11, start, 15, "$current"));
    item.children.push(at);
    statements.push(item);
    return statements;
}

pub fn for_loop(var c: Cursor, start: Span, var errors: Array<Diagnostic>): SyntaxNode {
    let element = pattern(c, errors);
    if errors.len() > 0 { return element; }
    if !c.eat_word("in") { errors.push(c.error("expected 'in'")); return element; }
    let source = condition_expr(c, errors);
    if errors.len() > 0 { return source; }
    let body = seeded_block(c, false, prelude(start, element), errors);
    if errors.len() > 0 { return body; }
    var branch = SyntaxNode.new(39, start.join(body.span));
    var scope = SyntaxNode.new(30, start.join(body.span));
    var collection = SyntaxNode.new(32, start.synthetic(0));
    collection.children.push(named(28, start, 0, ""));
    collection.children.push(source);
    scope.children.push(collection);

    var index = SyntaxNode.new(32, start.synthetic(2));
    index.flags = 1;
    var binding = named(28, start, 2, "$index");
    binding.flags = 1;
    index.children.push(binding);
    var size = SyntaxNode.new(1, start.synthetic(2));
    size.names.push(String.new("usize"));
    index.children.push(size);
    var zero = SyntaxNode.new(10, start.synthetic(1));
    zero.names.push(String.new("0"));
    index.children.push(zero);
    scope.children.push(index);

    var condition = SyntaxNode.new(13, start.synthetic(3));
    condition.names.push(String.new("<"));
    condition.children.push(named(11, start, 4, "$index"));
    condition.children.push(member_call(start, 5, "len"));
    var statement = SyntaxNode.new(31, start.join(body.span));
    var iteration = SyntaxNode.new(38, start.synthetic(20));
    iteration.children.push(condition);
    iteration.children.push(body);
    statement.children.push(iteration);
    scope.children.push(statement);
    branch.children.push(scope);
    return branch;
}
