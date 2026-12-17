// Validate constructors before destructors. Move ordinary methods and
// lifecycle entries after all type declarations in stable declaration order.
use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.captures.named;
use crate.loader.site;
use crate.expressions.copy_node;
use crate.diagnostic.Diagnostic;
use crate.signatures.generic_count;
use crate.environment.{qualified,generated};
use crate.closures.copy_item;

fn class_type(tag: u8): bool { return tag==14 || tag==15; }

fn lifecycle(node: SyntaxNode, init: bool): SyntaxNode {
    let name = if init { String.new("$init") } else { String.new("$drop") };
    var f = named(26,name,node.span);
    f.flags = 4;
    var receiver = SyntaxNode.new(27,site(node.span));
    receiver.flags = 3;
    var binding = named(28,String.new("this"),node.span);
    binding.flags = 1;
    receiver.children.push(binding);
    f.children.push(receiver);
    if init {
        var i: usize = 0;
        while i+1 < node.children.len() { f.children.push(copy_node(node.children[i])); i += 1; }
    }
    f.children.push(SyntaxNode.new(2,site(node.span)));
    if init { f.children.push(copy_node(node.children[node.children.len()-1])); }
    else { f.children.push(copy_node(node)); }
    return f;
}

fn function(item: ModuleDecl, method: SyntaxNode): ModuleDecl {
    let name = qualified(item.name,method.names[0]);
    var f = SyntaxNode.new(26,site(method.span));
    f.flags = method.flags & 243;
    var i: usize = 0;
    let count = generic_count(item.nodes);
    while i < count { f.children.push(copy_node(item.nodes[i])); i += 1; }
    i = 0;
    while i < method.children.len() {
        var child = copy_node(method.children[i]);
        if child.kind==27 && (child.flags & 2)!=0 {
            var receiver = named(1,item.name,child.span);
            crate.base_calls.arguments(item.nodes,receiver);
            if child.children.len()==1 { child.children.push(receiver); }
            else { child.children.set(1,receiver); }
        }
        f.children.push(child);
        i += 1;
    }
    var nodes: Array<SyntaxNode> = [];
    nodes.push(f);
    var result = generated(12,name,nodes,method.span);
    result.hidden = (method.flags & 4)!=0;
    return result;
}

fn constructors(item: ModuleDecl, var errors: Array<Diagnostic>) {
    var seen = false;
    var i: usize = 0;
    while i < item.nodes.len() {
        if item.nodes[i].kind == 52 {
            if seen {
                errors.push(Diagnostic.new("E0393",String.new("duplicate constructor"),site(item.nodes[i].span)));
                return;
            }
            seen = true;
            var j: usize = 0;
            while j+1 < item.nodes[i].children.len() {
                if (item.nodes[i].children[j].flags & 2)!=0 {
                    errors.push(Diagnostic.new("E0393",String.new("constructor receiver is implicit"),site(item.nodes[i].children[j].span)));
                    return;
                }
                j += 1;
            }
        }
        i += 1;
    }
}

fn collect(item: ModuleDecl, var functions: Array<ModuleDecl>, var errors: Array<Diagnostic>): ModuleDecl {
    let aggregate = class_type(item.node_tag) || item.node_tag == 19;
    var copied = false;
    var seen_drop = false;
    var empty = class_type(item.node_tag);
    var i: usize = 0;
    while i < item.attrs.len() {
        if item.attrs[i].flags==1 || item.attrs[i].flags==2 { copied = true; }
        i += 1;
    }
    var nodes: Array<SyntaxNode> = [];
    i = 0;
    while i < item.nodes.len() && errors.len()==0 {
        let k = item.nodes[i].kind;
        if k==52 || k==54 { empty = false; }
        if aggregate && k==26 { functions.push(function(item,item.nodes[i])); }
        else if class_type(item.node_tag) && k==52 { functions.push(function(item,lifecycle(item.nodes[i],true))); }
        else if aggregate && k==30 {
            if seen_drop || copied {
                let message = if seen_drop { "duplicate destructor" } else { "Copy type cannot declare a destructor" };
                errors.push(Diagnostic.new("E0390",String.new(message),site(item.nodes[i].span)));
            } else {
                seen_drop = true;
                functions.push(function(item,lifecycle(item.nodes[i],false)));
            }
        } else { nodes.push(copy_node(item.nodes[i])); }
        i += 1;
    }
    if empty {
        var init = SyntaxNode.new(52,site(item.span));
        init.children.push(SyntaxNode.new(30,site(item.span)));
        functions.push(function(item,lifecycle(init,true)));
    }
    return copy_item(item,nodes);
}

pub fn prepare(items: Array<ModuleDecl>, var output: Array<ModuleDecl>, var errors: Array<Diagnostic>) {
    var i: usize = 0;
    while i < items.len() && errors.len()==0 {
        if class_type(items[i].node_tag) { constructors(items[i],errors); }
        i += 1;
    }
    var functions: Array<ModuleDecl> = [];
    i = 0;
    while i < items.len() && errors.len()==0 {
        output.push(collect(items[i],functions,errors));
        i += 1;
    }
    i = 0;
    while i < functions.len() && errors.len()==0 {
        var nodes: Array<SyntaxNode> = [];
        nodes.push(copy_node(functions[i].nodes[0]));
        output.push(copy_item(functions[i],nodes));
        i += 1;
    }
}
