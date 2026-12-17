// Specialize type arguments in both signatures and bodies. Alpha-convert
// method parameters first, then apply the surrounding type's arguments.
use core.string.String;
use crate.types.SyntaxNode;
use crate.signatures.{Bindings,generic_count};
use crate.diagnostic.append_number;
use crate.expressions.{copy_name,copy_node};
use crate.captures.{header,named};
use crate.loader.contains;

fn hide(pattern: SyntaxNode, var names: Array<String>) {
    if pattern.kind == 28 { names.push(copy_name(pattern.names[0])); }
    if pattern.kind == 40 || pattern.kind == 41 || pattern.kind == 47 || pattern.kind == 48 {
        var i: usize = 0;
        while i < pattern.children.len() { hide(pattern.children[i],names); i += 1; }
    }
}

fn scoped(bindings: Bindings, node: SyntaxNode, var locals: Array<String>, argument: bool, use_site: bool): SyntaxNode {
    let k = node.kind;
    if k == 11 && contains(locals,node.names[0]) { return copy_node(node); }
    if k == 1 && argument && node.names.len()==1 && contains(locals,node.names[0]) { return copy_node(node); }
    if k == 11 || (k == 1 && node.children.len()==0) {
        var replaced = bindings.apply(node,argument);
        if use_site { replaced.span = crate.loader.site(node.span); }
        return replaced;
    }
    let base = locals.len();
    var result = header(node);
    var i: usize = 0;
    while i < node.children.len() {
        let child = node.children[i].kind;
        if k == 26 && child == 30 {
            var j: usize = 0;
            while j < i {
                if node.children[j].kind == 27 { hide(node.children[j].children[0],locals); }
                j += 1;
            }
        }
        let arg = k == 1 || (k == 49 && i+1 < node.children.len());
        result.children.push(scoped(bindings,node.children[i],locals,arg,use_site));
        if (k == 30 && child == 32) || (k == 45 && i == 0) {
            if k == 30 { hide(node.children[i].children[0],locals); }
            else { hide(node.children[i],locals); }
        }
        i += 1;
    }
    while locals.len() > base { locals.pop(); }
    return result;
}

fn fresh(node: SyntaxNode, index: usize): String {
    var name = String.new("#localSourceId(");
    append_number(name,node.span.source);
    name.append("):");
    append_number(name,node.span.start);
    name.append(":");
    append_number(name,index);
    return name;
}

pub fn method(node: SyntaxNode, bindings: Bindings): SyntaxNode {
    let count = generic_count(node.children);
    var alpha = Bindings.new();
    var i: usize = 0;
    while i < count {
        let k: u8 = if node.children[i].kind==4 { 1 } else { 11 };
        alpha.add(node.children[i].names[0],named(k,fresh(node,i),node.children[i].span));
        i += 1;
    }
    var locals: Array<String> = [];
    let substituted = scoped(alpha,node,locals,false,false);
    var renamed = header(substituted);
    i = 0;
    while i < substituted.children.len() {
        var part = copy_node(substituted.children[i]);
        if i < count { part.names.set(0,fresh(node,i)); }
        renamed.children.push(part);
        i += 1;
    }
    return scoped(bindings,renamed,locals,false,false);
}

// Substitute the actual generic arguments of a function. Its own type
// parameters have now been bound, so only value-level shadowing remains.
pub fn function(template: SyntaxNode, bindings: Bindings): SyntaxNode {
    var body = header(template);
    var i = generic_count(template.children);
    while i < template.children.len() {
        body.children.push(copy_node(template.children[i]));
        i += 1;
    }
    var locals: Array<String> = [];
    return scoped(bindings,body,locals,false,true);
}
