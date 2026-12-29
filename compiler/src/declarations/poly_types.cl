use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.captures.{named,header};
use crate.expressions.{copy_node,copy_name};
use crate.diagnostic.append_number;
use crate.loader.contains;

pub fn polymorphic(key: String): bool {
    let prefix = "$poly$";
    if key.len()<=prefix.len() { return false; }
    var i: usize = 0;
    while i<prefix.len() {
        if key.at(i)!=prefix[i] { return false; }
        i += 1;
    }
    return true;
}

pub fn prefixed(prefix: str, name: String): String {
    var result = String.new(prefix);
    result.append_string(name);
    return result;
}

fn boolean(var result: String, yes: bool) {
    if yes { result.append("true"); } else { result.append("false"); }
}

fn describe(var result: String, ty: SyntaxNode) {
    let k = ty.kind;
    let n = ty.children.len();
    var i: usize = 0;
    if k==1 {
        while i < ty.names.len() {
            if i>0 { result.append("::"); }
            result.append_string(ty.names[i]);
            i += 1;
        }
        if n==0 { return; }
        result.append("<");
    } else if k==2 { result.append("("); }
    else if k==9 {
        result.append("{");
        describe(result,ty.children[0]);
        result.append(";");
        describe(result,ty.children[1]);
        result.append("}");
        return;
    } else if k==58 {
        result.append("*");
        boolean(result,(ty.flags & 1)!=0);
        describe(result,ty.children[0]);
        return;
    } else if k==3 {
        result.append("fn");
        if (ty.flags & 16)!=0 { result.append("C"); }
        boolean(result,(ty.flags & 1)!=0);
        result.append(":");
        boolean(result,(ty.flags & 2)!=0);
        result.append(":");
        boolean(result,(ty.flags & 4)!=0);
        result.append("(");
    } else if k==10 || k==11 { result.append_string(ty.names[0]); return; }
    else if k==15 { describe(result,ty.children[0]); return; }
    else if k==12 || k==13 {
        result.append("(");
        if k==13 { describe(result,ty.children[0]); }
        result.append_string(ty.names[0]);
        describe(result,ty.children[n-1]);
        result.append(")");
        return;
    } else {
        result.append("invalid-constant-at-");
        append_number(result,ty.span.source);
        result.append("-");
        append_number(result,ty.span.start);
        return;
    }
    i = 0;
    let end = if k==3 { n-1 } else { n };
    while i < end {
        if i>0 { result.append(","); }
        if k==3 { boolean(result,(ty.children[i].flags & 8)!=0); }
        describe(result,ty.children[i]);
        i += 1;
    }
    if k==1 { result.append(">"); }
    else { result.append(")"); }
    if k==3 { result.append("->"); describe(result,ty.children[n-1]); }
}

pub fn name_of(ty: SyntaxNode): String {
    var result = String.new("");
    describe(result,ty);
    return result;
}

pub fn dynamic(ty: SyntaxNode): bool {
    return ty.kind==1 && ty.names.len()==1 && ty.names[0].equals(String.new("$dyn")) &&
        ty.children.len()==1 && crate.signatures.is_type(ty.children[0].kind);
}

fn shadowed(nodes: Array<SyntaxNode>, name: String): bool {
    var i: usize = 0;
    while i < nodes.len() && (nodes[i].kind==4 || nodes[i].kind==5) {
        if nodes[i].names[0].equals(name) { return true; }
        i += 1;
    }
    return false;
}

pub fn change(node: SyntaxNode, roots: Array<String>, outer: Array<SyntaxNode>, inner: Array<SyntaxNode>, construct: bool): SyntaxNode {
    if node.kind==4 || node.kind==5 || (node.kind==27 && (node.flags & 2)!=0) ||
       (node.kind==54 && node.names[0].equals(String.new("$base"))) { return copy_node(node); }
    if !construct && dynamic(node) {
        var poly = named(1,prefixed("$poly$$dyn$",name_of(node.children[0])),node.span);
        poly.flags = node.flags;
        return poly;
    }
    var result = header(node);
    if !construct && node.kind==1 && node.names.len()==1 && contains(roots,node.names[0]) &&
        !shadowed(outer,node.names[0]) && !shadowed(inner,node.names[0]) {
        result.names.set(0,prefixed("$poly$",node.names[0]));
    }
    var i: usize = 0;
    while i < node.children.len() {
        let skip = i==0 && (node.kind==56 || node.kind==59);
        result.children.push(change(node.children[i],roots,outer,inner,skip));
        i += 1;
    }
    return result;
}

pub fn rewrite(item: ModuleDecl, roots: Array<String>): ModuleDecl {
    let empty: Array<SyntaxNode> = [];
    var nodes: Array<SyntaxNode> = [];
    var i: usize = 0;
    while i < item.nodes.len() {
        if item.nodes[i].kind == 26 {
            nodes.push(change(item.nodes[i],roots,item.nodes,item.nodes[i].children,false));
        } else if item.node_tag != 11 && crate.signatures.is_type(item.nodes[i].kind) {
            nodes.push(copy_node(item.nodes[i]));
        } else {
            nodes.push(change(item.nodes[i],roots,item.nodes,empty,false));
        }
        i += 1;
    }
    return crate.closures.copy_item(item,nodes);
}
