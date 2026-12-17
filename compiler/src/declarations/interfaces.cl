// A direct interface parameter becomes an independently inferred generic.
// Interface values in other positions retain their runtime representation.
use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.captures.{named,header};
use crate.loader.contains;
use crate.expressions.{copy_name,copy_node};
use crate.signatures.generic_count;
use crate.diagnostic.append_number;
use crate.forwarding.summaries;

fn shadows(nodes: Array<SyntaxNode>, name: String): bool {
    var i: usize = 0;
    while i < nodes.len() && (nodes[i].kind == 4 || nodes[i].kind == 5) {
        if nodes[i].names[0].equals(name) { return true; }
        i += 1;
    }
    return false;
}

fn active(node: SyntaxNode, interfaces: Array<String>, outer: Array<SyntaxNode>, inner: Array<SyntaxNode>): bool {
    return node.kind == 1 && node.names.len()==1 && contains(interfaces,node.names[0]) &&
        !shadows(outer,node.names[0]) && !shadows(inner,node.names[0]);
}

fn value(node: SyntaxNode, interfaces: Array<String>, outer: Array<SyntaxNode>, inner: Array<SyntaxNode>): SyntaxNode {
    if node.kind == 4 || node.kind == 5 || interfaces.len() == 0 { return copy_node(node); }
    if active(node,interfaces,outer,inner) {
        var wrapped = named(1,String.new("$dyn"),node.span);
        wrapped.flags = node.flags & 8;
        var item = copy_node(node);
        item.flags = node.flags & 247;
        wrapped.children.push(item);
        return wrapped;
    }
    var result = header(node);
    var i: usize = 0;
    while i < node.children.len() {
        result.children.push(value(node.children[i],interfaces,outer,inner));
        i += 1;
    }
    return result;
}

fn param_name(index: usize): String {
    var name = String.new("$interface-parameter-");
    append_number(name,index);
    return name;
}

fn function(node: SyntaxNode, interfaces: Array<String>, outer: Array<SyntaxNode>, forwarded: usize): SyntaxNode {
    var result = header(node);
    let count = generic_count(node.children);
    var i: usize = 0;
    while i < count { result.children.push(copy_node(node.children[i])); i += 1; }
    var converted: Array<bool> = [];
    while i < node.children.len() && node.children[i].kind == 27 {
        let direct = node.children[i].children.len() == 2 && active(node.children[i].children[1],interfaces,outer,node.children);
        converted.push(direct);
        if direct {
            var generic = named(4,param_name(i-count),node.children[i].span);
            generic.children.push(copy_node(node.children[i].children[1]));
            result.children.push(generic);
        }
        i += 1;
    }
    let end = i;
    i = count;
    while i < node.children.len() {
        if i < end && converted[i-count] {
            var param = header(node.children[i]);
            param.children.push(copy_node(node.children[i].children[0]));
            param.children.push(named(1,param_name(i-count),node.children[i].children[1].span));
            result.children.push(param);
        } else if i == end && forwarded > 0 {
            let at = count+forwarded-1;
            result.children.push(named(1,param_name(forwarded-1),node.children[at].children[1].span));
        } else {
            result.children.push(value(node.children[i],interfaces,outer,node.children));
        }
        i += 1;
    }
    return result;
}

pub fn prepare(items: Array<ModuleDecl>, var output: Array<ModuleDecl>) {
    var interfaces: Array<String> = [];
    var i: usize = 0;
    while i < items.len() {
        if items[i].node_tag == 13 { interfaces.push(copy_name(items[i].name)); }
        i += 1;
    }
    let known = summaries(items,interfaces);
    let empty: Array<SyntaxNode> = [];
    i = 0;
    while i < items.len() {
        let tag = items[i].node_tag;
        var nodes: Array<SyntaxNode> = [];
        var j: usize = 0;
        while j < items[i].nodes.len() {
            let kind = items[i].nodes[j].kind;
            if tag == 12 { nodes.push(function(items[i].nodes[j],interfaces,empty,known.find(items[i].name))); }
            else if kind == 26 { nodes.push(function(items[i].nodes[j],interfaces,items[i].nodes,0)); }
            else if tag != 11 && crate.signatures.is_type(kind) { nodes.push(copy_node(items[i].nodes[j])); }
            else { nodes.push(value(items[i].nodes[j],interfaces,items[i].nodes,empty)); }
            j += 1;
        }
        output.push(crate.closures.copy_item(items[i],nodes));
        i += 1;
    }
}
