// Resolve type members against the lexical owner of the enclosing method.
// The caller's module never grants access to a private field.
use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.loader.site;
use crate.hir.{Node,fail};
use crate.diagnostic.{Diagnostic,DiagnosticNote,append_scalar};
use crate.expressions.{copy_name,copy_node};
use crate.captures.named;
use crate.nominals.Registry;

pub fn owner(name: String): String {
    var end = name.len();
    while end>0 && name.at(end-1)!=46 { end -= 1; }
    var result = String.new("");
    var i: usize = 0;
    while i+1 < end {
        append_scalar(result,name.at(i) as u32);
        i += 1;
    }
    return result;
}

pub fn access(method: ModuleDecl, caller: String, span: crate.source.Span, var errors: Array<Diagnostic>) {
    if !method.hidden { return; }
    let lexical = owner(method.name);
    if lexical.len()==0 && method.nodes[0].span.source==span.source { return; }
    if lexical.len()!=0 && lexical.equals(caller) { return; }
    var d = Diagnostic.new("E0352",String.new("private function or method is not accessible here"),site(span));
    d.notes.push(DiagnosticNote.new(site(method.nodes[0].span),String.new("private declaration is here")));
    errors.push(d);
}

fn project(value: Node, bases: Array<usize>, offset: usize, depth: usize, index: usize,
           table: Registry, span: crate.source.Span): Node {
    if offset==depth { return value; }
    var parent = Node.new(25,span);
    parent.slot = bases[offset];
    parent.ty = copy_name(table.instances[index].fields[parent.slot].name);
    let next = table.find(parent.ty);
    parent.children.push(value);
    return project(parent,bases,offset+1,depth,next,table,span);
}

pub fn field(expr: SyntaxNode, value: Node, lexical: String, items: Array<ModuleDecl>, table: Registry, var errors: Array<Diagnostic>): Node {
    let index = table.find(value.ty);
    if index==table.instances.len() {
        var message = String.new("member access requires an aggregate, found ");
        message.append_string(crate.hir.debug_name(value.ty));
        message.append(" for ");
        message.append_string(expr.names[0]);
        errors.push(Diagnostic.new("E0900",message,site(expr.span)));
        return Node.new(0,expr.span);
    }
    // A method written in a base class keeps its lexical field even if a
    // derived class shadows it. External reads select the nearest field.
    var current = index;
    var bases: Array<usize> = [];
    var depth = table.instances.len()+1;
    var node: usize = 0;
    var field: usize = 0;
    while current<table.instances.len() && bases.len()<=table.instances.len() {
        let owner = table.instances[current].declaration;
        var i = crate.signatures.generic_count(items[owner].nodes);
        var slot: usize = 0;
        var base = table.instances[current].fields.len();
        while i<items[owner].nodes.len() {
            if items[owner].nodes[i].kind==54 {
                let name = items[owner].nodes[i].names[0];
                if name.equals(expr.names[0]) && (depth>table.instances.len() || lexical.equals(items[owner].name)) {
                    depth = bases.len();
                    node = i;
                    field = slot;
                }
                if name.equals(String.new("$base")) { base = slot; }
                slot += 1;
            }
            i += 1;
        }
        if (depth==bases.len() && lexical.equals(items[owner].name)) || base>=table.instances[current].fields.len() { break; }
        bases.push(base);
        current = table.find(table.instances[current].fields[base].name);
    }
    if depth>table.instances.len() { return fail(expr.span,"E0351","unknown class or struct field",errors); }
    current = index;
    var i: usize = 0;
    while i<depth {
        current = table.find(table.instances[current].fields[bases[i]].name);
        i += 1;
    }
    let id = table.instances[current].declaration;
    if (items[id].nodes[node].flags & 1)!=0 && !lexical.equals(items[id].name) {
        var d = Diagnostic.new("E0352",String.new("private field is accessible only inside its declaring type"),site(expr.span));
        d.notes.push(DiagnosticNote.new(site(items[id].nodes[node].span),String.new("private field is declared here")));
        errors.push(d);
        return Node.new(0,expr.span);
    }
    var result = Node.new(25,expr.span);
    result.slot = field;
    result.ty = table.field_type(current,value.layout,field);
    result.layout = table.inner(value.layout,field);
    result.children.push(project(value,bases,0,depth,index,table,expr.span));
    return crate.modes.load(result,table);
}

pub fn dispatch(source: SyntaxNode, target: String, receiver: SyntaxNode, start: usize): SyntaxNode {
    var call = SyntaxNode.new(19,site(source.span));
    call.children.push(named(11,target,source.span));
    if receiver.kind!=0 { call.children.push(copy_node(receiver)); }
    var i = start;
    while i < source.children.len() {
        call.children.push(copy_node(source.children[i]));
        i += 1;
    }
    return call;
}

pub fn accessor(field: SyntaxNode, op: String): SyntaxNode {
    var name = crate.poly_types.prefixed("$field$",op);
    name.append("$");
    name.append_string(field.names[0]);
    var member = named(18,name,field.span);
    member.children.push(copy_node(field.children[0]));
    return member;
}
