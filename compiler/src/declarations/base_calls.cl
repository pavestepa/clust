use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.source.Span;
use crate.diagnostic.Diagnostic;
use crate.expressions.copy_node;
use crate.captures.{named,header};
use crate.loader.site;
use crate.signatures.generic_count;

pub fn helper(owner: String, actual: String, method: String, hidden: bool): String {
    var name = String.new("");
    name.append_string(owner);
    if hidden { name.append(".$private$body$"); } else { name.append(".$body$"); }
    name.append_string(actual);
    name.append("$");
    name.append_string(method);
    return name;
}

pub fn arguments(nodes: Array<SyntaxNode>, var target: SyntaxNode) {
    var i: usize = 0;
    while i < nodes.len() && (nodes[i].kind == 4 || nodes[i].kind == 5) {
        let k: u8 = if nodes[i].kind == 4 { 1 } else { 11 };
        target.children.push(named(k,nodes[i].names[0],nodes[i].span));
        i += 1;
    }
}

pub fn call(name: String, types: SyntaxNode, arguments: Array<SyntaxNode>, span: Span): SyntaxNode {
    var result = SyntaxNode.new(19,site(span));
    let generic = types.children.len() > 0;
    if generic { result.kind = 50; }
    else { result.children.push(named(11,name,span)); }
    var i: usize = 0;
    while i < arguments.len() { result.children.push(copy_node(arguments[i])); i += 1; }
    if generic {
        var target = copy_node(types);
        target.children.push(named(11,name,span));
        result.children.push(target);
    }
    return result;
}

fn initialize_base(edge: SyntaxNode, args: Array<SyntaxNode>, span: Span): SyntaxNode {
    var result = named(14,String.new("="),span);
    var place = named(18,String.new("$base"),span);
    place.children.push(named(11,String.new("this"),span));
    result.children.push(place);
    var value = SyntaxNode.new(56,site(span));
    var ty = copy_node(edge);
    ty.span = site(span);
    value.children.push(ty);
    var i: usize = 0;
    while i < args.len() { value.children.push(copy_node(args[i])); i += 1; }
    result.children.push(value);
    return result;
}

fn declares(item: ModuleDecl, name: String): bool {
    var i: usize = 0;
    while i < item.nodes.len() {
        if item.nodes[i].kind==26 && (item.nodes[i].flags & 4)==0 && item.nodes[i].names[0].equals(name) { return true; }
        i += 1;
    }
    return false;
}

fn base_call(items: Array<ModuleDecl>, bases: Array<usize>, owner: usize, actual: usize, init: bool, node: SyntaxNode,
             callee: SyntaxNode, args: Array<SyntaxNode>, var errors: Array<Diagnostic>): SyntaxNode {
    let base = bases[owner];
    if base == items.len() {
        errors.push(Diagnostic.new("E0413",String.new("root class has no super"),site(node.span)));
    } else if callee.names[0].equals(String.new("new")) {
        if !init { errors.push(Diagnostic.new("E0393",String.new("super.new is only valid in a derived constructor"),site(node.span))); }
        else { return initialize_base(items[owner].nodes[generic_count(items[owner].nodes)],args,node.span); }
    } else {
        var target = base;
        while target < items.len() && !declares(items[target],callee.names[0]) { target = bases[target]; }
        if target == items.len() {
            errors.push(Diagnostic.new("E0413",String.new("super method is not accessible"),site(node.span)));
        } else {
            let name = helper(items[target].name,items[actual].name,callee.names[0],false);
            var types = SyntaxNode.new(49,site(node.span));
            arguments(items[actual].nodes,types);
            if node.kind == 50 {
                let last = node.children.len()-1;
                var j: usize = 0;
                while j+1 < node.children[last].children.len() {
                    types.children.push(copy_node(node.children[last].children[j]));
                    j += 1;
                }
            }
            var values: Array<SyntaxNode> = [];
            values.push(named(11,String.new("this"),node.span));
            var i: usize = 0;
            while i < args.len() { values.push(copy_node(args[i])); i += 1; }
            return call(name,types,values,node.span);
        }
    }
    return copy_node(node);
}

fn is_super(callee: SyntaxNode): bool {
    return callee.kind==18 && callee.children[0].kind==11 && callee.children[0].names[0].equals(String.new("super"));
}

pub fn rewrite(items: Array<ModuleDecl>, bases: Array<usize>, owner: usize, actual: usize, init: bool,
               node: SyntaxNode, var errors: Array<Diagnostic>): SyntaxNode {
    let k = node.kind;
    if k==53 && errors.len()==0 { errors.push(Diagnostic.new("E0405",String.new("closure was not lowered"),site(node.span))); }
    if errors.len() > 0 || crate.signatures.is_type(k) || k==27 || k==4 || k==5 { return copy_node(node); }
    var result = header(node);
    var i: usize = 0;
    if k==19 || k==50 {
        let n = node.children.len();
        let end = if k==19 { n } else { n-1 };
        if k==19 { i = 1; }
        var args: Array<SyntaxNode> = [];
        while i < end {
            args.push(rewrite(items,bases,owner,actual,init,node.children[i],errors));
            i += 1;
        }
        if errors.len()!=0 { return result; }
        if k==19 {
            if is_super(node.children[0]) { return base_call(items,bases,owner,actual,init,node,node.children[0],args,errors); }
            result.children.push(rewrite(items,bases,owner,actual,init,node.children[0],errors));
        } else {
            let index = node.children[end].children.len()-1;
            if is_super(node.children[end].children[index]) {
                return base_call(items,bases,owner,actual,init,node,node.children[end].children[index],args,errors);
            }
        }
        i = 0;
        while i < args.len() { result.children.push(copy_node(args[i])); i += 1; }
        i = end;
    }
    while i < node.children.len() {
        result.children.push(rewrite(items,bases,owner,actual,init,node.children[i],errors));
        i += 1;
    }
    return result;
}
