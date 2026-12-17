use core.string.String;
use crate.modules.{ModuleDecl, Binding};
use crate.types.SyntaxNode;
use crate.source.Span;
use crate.expressions.{copy_name, copy_node};
use crate.loader.{site,contains};
use crate.captures.{Local, Captures, named, find};
use crate.diagnostic.{Diagnostic,append_number};

pub fn generated(tag: u8, name: String, nodes: Array<SyntaxNode>, span: Span): ModuleDecl {
    let attrs: Array<SyntaxNode> = [];
    let scope: Array<String> = [];
    let imports: Array<Binding> = [];
    let children: Array<ModuleDecl> = [];
    return ModuleDecl.new(attrs,nodes,tag,scope,imports,copy_name(name),false,false,children,site(span));
}

pub fn helper_name(scoped: bool, span: Span): String {
    var name = if scoped { String.new("$scoped$") } else { String.new("$closure$") };
    append_number(name,span.source);
    name.append("$");
    append_number(name,span.start);
    return name;
}

pub fn qualified(owner: String, name: String): String {
    var result = String.new("");
    if owner.len() > 0 { result.append_string(owner); result.append("."); }
    result.append_string(name);
    return result;
}

pub fn generic_types(generics: Array<SyntaxNode>, var target: SyntaxNode) {
    var i: usize = 0;
    while i < generics.len() {
        let kind: u8 = if generics[i].kind == 4 { 1 } else { 11 };
        target.children.push(named(kind,generics[i].names[0],generics[i].span));
        i += 1;
    }
}

pub fn parameter(name: String, span: Span, ty: SyntaxNode, change: bool): SyntaxNode {
    var param = SyntaxNode.new(27,site(span));
    var pattern = named(28,name,span);
    pattern.flags = if change { 3 } else { 2 };
    param.flags = pattern.flags;
    param.children.push(pattern);
    param.children.push(copy_node(ty));
    return param;
}

pub fn same_type(a: SyntaxNode, b: SyntaxNode): bool {
    if a.kind != b.kind || (a.flags & 247) != (b.flags & 247) || a.names.len() != b.names.len() || a.children.len() != b.children.len() { return false; }
    var i: usize = 0;
    while i < a.names.len() {
        if !a.names[i].equals(b.names[i]) { return false; }
        i += 1;
    }
    i = 0;
    while i < a.children.len() {
        if a.children[i].span.source != b.children[i].span.source || a.children[i].span.start != b.children[i].span.start ||
            a.children[i].span.end != b.children[i].span.end || !same_type(a.children[i],b.children[i]) { return false; }
        i += 1;
    }
    return true;
}

fn compatible(method: SyntaxNode, target: SyntaxNode): bool {
    if target.kind != 26 || !target.names[0].equals(String.new("call")) { return false; }
    let count = method.children.len()-1;
    let required = if target.children[target.children.len()-1].kind == 30 { target.children.len()-1 } else { target.children.len() };
    if count != required || ((method.flags & 1) != 0 && (target.flags & 1) == 0) { return false; }
    var i: usize = 0;
    while i+1 < count {
        if target.children[i].kind != 27 || method.children[i].flags != target.children[i].flags { return false; }
        if i > 0 && !same_type(method.children[i].children[1],target.children[i].children[1]) { return false; }
        i += 1;
    }
    return same_type(method.children[i],target.children[i]);
}

fn environment_init(ty: SyntaxNode, span: Span): SyntaxNode {
    var result = SyntaxNode.new(52,site(span));
    var param = SyntaxNode.new(27,span.synthetic(1));
    param.children.push(named(28,String.new("$environment"),span.synthetic(1)));
    param.children.push(copy_node(ty));
    result.children.push(param);
    var body = SyntaxNode.new(30,site(span));
    var statement = SyntaxNode.new(31,span.synthetic(6));
    var assignment = named(14,String.new("="),span.synthetic(5));
    var field = named(18,String.new("$captures"),span.synthetic(3));
    field.children.push(named(11,String.new("this"),span.synthetic(2)));
    assignment.children.push(field);
    assignment.children.push(named(11,String.new("$environment"),span.synthetic(4)));
    statement.children.push(assignment);
    body.children.push(statement);
    result.children.push(body);
    return result;
}

pub fn function_node(source: SyntaxNode, generics: Array<SyntaxNode>): SyntaxNode {
    var function = SyntaxNode.new(26,site(source.span));
    function.flags = source.flags | 64;
    var i: usize = 0;
    while i < generics.len() { function.children.push(copy_node(generics[i])); i += 1; }
    return function;
}

pub fn target(name: String, generics: Array<SyntaxNode>, span: Span): SyntaxNode {
    if generics.len() == 0 { return named(11,name,span); }
    var result = SyntaxNode.new(49,site(span));
    generic_types(generics,result);
    result.children.push(named(11,name,span));
    return result;
}

fn delegate(method: SyntaxNode, helper: String, generics: Array<SyntaxNode>, var errors: Array<Diagnostic>): SyntaxNode {
    var result = named(26,String.new("call"),method.span);
    result.flags = method.flags;
    let callee = target(helper,generics,method.span);
    var call = SyntaxNode.new(19,site(method.span));
    if generics.len() == 0 { call.children.push(copy_node(callee)); }
    else { call.kind = 50; }
    var i: usize = 0;
    while i+1 < method.children.len() {
        if method.children[i].kind == 27 {
            if method.children[i].children[0].kind != 28 {
                errors.push(Diagnostic.new("E0405",String.new("capturing method closures require named parameters"),site(method.children[i].span)));
                return result;
            }
            call.children.push(named(11,method.children[i].children[0].names[0],method.children[i].span));
        }
        result.children.push(copy_node(method.children[i]));
        i += 1;
    }
    if generics.len() > 0 { call.children.push(callee); }
    var body = SyntaxNode.new(30,site(method.span));
    var ret = SyntaxNode.new(33,site(method.span));
    ret.children.push(call);
    body.children.push(ret);
    result.children.push(body);
    return result;
}

pub fn owned(items: Array<ModuleDecl>, source: SyntaxNode, captures: Captures, locals: Array<Local>, owner: String, generics: Array<SyntaxNode>, var generated_items: Array<ModuleDecl>, var errors: Array<Diagnostic>): SyntaxNode {
    let name = helper_name(false,source.span);
    var ty = named(1,name,source.span);
    generic_types(generics,ty);
    var method = named(26,String.new("call"),source.span);
    method.flags = source.flags | 72;
    let writable = (source.flags & 2) != 0 || captures.mutated();
    method.children.push(parameter(String.new("this"),source.span,ty,writable));
    var i: usize = 0;
    while i < source.children.len() { method.children.push(copy_node(source.children[i])); i += 1; }
    var members: Array<SyntaxNode> = [];
    i = 0;
    while i < generics.len() { members.push(copy_node(generics[i])); i += 1; }
    i = 0;
    while i < items.len() {
        if items[i].node_tag == 13 && items[i].nodes.len() == 1 && compatible(method,items[i].nodes[0]) {
            members.push(named(1,items[i].name,source.span));
        }
        i += 1;
    }
    var tuple = SyntaxNode.new(2,site(source.span));
    var values = SyntaxNode.new(16,source.span.synthetic(7));
    i = 0;
    while i < captures.order.len() {
        let at = captures.order[i];
        let index = find(locals,captures.names[at]);
        tuple.children.push(copy_node(locals[index].ty));
        values.children.push(named(11,captures.names[at],captures.locations[at]));
        i += 1;
    }
    var field = named(54,String.new("$captures"),source.span);
    field.children.push(copy_node(tuple));
    members.push(field);
    members.push(environment_init(tuple,source.span));
    if owner.len() > 0 {
        let helper = qualified(owner,name);
        var function = function_node(source,generics);
        i = 0;
        while i < method.children.len() { function.children.push(copy_node(method.children[i])); i += 1; }
        var nodes: Array<SyntaxNode> = [];
        nodes.push(function);
        generated_items.push(generated(12,helper,nodes,source.span));
        members.push(delegate(method,helper,generics,errors));
    } else { members.push(method); }
    generated_items.push(generated(14,name,members,source.span));
    var value = SyntaxNode.new(56,site(source.span));
    value.children.push(ty);
    value.children.push(values);
    return value;
}
