// Validation uses sorted declaration names and a depth-first parent walk.
// Keep the lexical owner of every method when walking a generic base chain.
use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.diagnostic.{Diagnostic,DiagnosticNote};
use crate.source.Span;
use crate.loader.{site,contains};
use crate.constants.{Values,evaluate,order};
use crate.expressions.copy_name;
use crate.signatures.{generic_count,is_type,parent,compatible};

fn aggregate(tag: u8): bool { return tag == 14 || tag == 15 || tag == 19; }

fn error(var errors: Array<Diagnostic>, span: Span, code: str, message: str) {
    if errors.len() == 0 { errors.push(Diagnostic.new(code,String.new(message),site(span))); }
}

fn lookup(items: Array<ModuleDecl>, name: String, trait_only: bool): usize {
    var i: usize = 0;
    while i < items.len() {
        let tag = items[i].node_tag;
        if ((trait_only && tag == 13) || (!trait_only && (tag == 10 || aggregate(tag)))) && name.equals(items[i].name) { return i; }
        i += 1;
    }
    return items.len();
}

fn path(node: SyntaxNode): String {
    var name = String.new("");
    var i: usize = 0;
    while i < node.names.len() {
        if i > 0 { name.append("::"); }
        name.append_string(node.names[i]);
        i += 1;
    }
    return name;
}

fn override_error(method: SyntaxNode, inherited: SyntaxNode, message: str, note: String, var errors: Array<Diagnostic>) {
    if errors.len() != 0 { return; }
    var diagnostic = Diagnostic.new("E0411",String.new(message),site(method.span));
    diagnostic.notes.push(DiagnosticNote.new(site(inherited.span),note));
    errors.push(diagnostic);
}

fn check_method(items: Array<ModuleDecl>, parents: Array<usize>, edges: Array<usize>, child: usize, owner: usize,
                inherited: SyntaxNode, method: SyntaxNode, constants: Values, var errors: Array<Diagnostic>) {
    if (method.flags & 8) == 0 {
        override_error(method,inherited,"method conflicts with an inherited declaration; visibility and instance dispatch must be preserved",
                       String.new("inherited method is declared here"),errors);
    } else if (inherited.flags & 8) == 0 {
        override_error(method,inherited,"cannot override a non-virtual method",String.new("inherited method is declared here"),errors);
    } else if !compatible(items,parents,edges,child,owner,inherited,method,constants,errors) {
        var note = String.new("required by inherited method in '");
        note.append_string(items[owner].name);
        note.append("'");
        override_error(method,inherited,"override signature or receiver mode differs",note,errors);
    }
}

fn check_member(items: Array<ModuleDecl>, parents: Array<usize>, edges: Array<usize>, id: usize,
                member: SyntaxNode, constants: Values, var errors: Array<Diagnostic>) {
    var owner = parents[id];
    var field = false;
    var method = false;
    while owner < items.len() && errors.len() == 0 && (!field || !method) {
        var i: usize = 0;
        while i < items[owner].nodes.len() && errors.len() == 0 {
            let k = items[owner].nodes[i].kind;
            if ((k == 54 && !field) || (k == 26 && !method)) && items[owner].nodes[i].names[0].equals(member.names[0]) {
                let hidden = if k == 54 { (items[owner].nodes[i].flags & 1) != 0 } else { (items[owner].nodes[i].flags & 4) != 0 };
                if k == 54 { field = true; } else { method = true; }
                if !hidden {
                    if member.kind == 54 { error(errors,member.span,"E0411","field hides an inherited member"); }
                    else if k == 54 { error(errors,member.span,"E0411","method hides an inherited field"); }
                    else { check_method(items,parents,edges,id,owner,items[owner].nodes[i],member,constants,errors); }
                }
            }
            i += 1;
        }
        owner = parents[owner];
    }
}

fn check_base(items: Array<ModuleDecl>, id: usize, base: SyntaxNode, first: bool, assigned: bool,
              constants: Values, var errors: Array<Diagnostic>): usize {
    let absent = items.len();
    if base.kind != 1 {
        error(errors,base.span,"E0410","base must name a class or interface");
        return absent;
    }
    let name = path(base);
    if lookup(items,name,true) != absent { return absent; }
    let index = lookup(items,name,false);
    if index == absent { error(errors,base.span,"E0410","unknown base class or interface"); }
    else if items[index].node_tag == 15 { error(errors,base.span,"E0410","a struct cannot be a base class"); }
    else if items[index].node_tag != 14 { error(errors,base.span,"E0410","concrete parent must be a class"); }
    else if items[id].node_tag != 14 { error(errors,base.span,"E0410","struct cannot inherit a concrete type"); }
    else if assigned { error(errors,base.span,"E0410","class can have only one class parent"); }
    else if !first { error(errors,base.span,"E0410","class parent must precede interfaces"); }
    else {
        let bindings = parent(items[index],base,constants,errors);
        return index;
    }
    return absent;
}

class Hierarchy {
    state: Array<u8>;
    parents: Array<usize>;
    edges: Array<usize>;
    new(count: usize) {
        var state: Array<u8> = [];
        var parents: Array<usize> = [];
        var edges: Array<usize> = [];
        while state.len() < count { state.push(0); parents.push(count); edges.push(0); }
        self.state = state;
        self.parents = parents;
        self.edges = edges;
    }

    pub fn visit(var self, items: Array<ModuleDecl>, id: usize, depth: usize, constants: Values, var errors: Array<Diagnostic>) {
        if self.state[id] == 2 { return; }
        if self.state[id] == 1 { error(errors,items[id].span,"E0410","cycle in class inheritance"); return; }
        if depth >= 32 { error(errors,items[id].span,"E0410","class inheritance nesting limit exceeded"); return; }
        self.state[id] = 1;
        let start = generic_count(items[id].nodes);
        var i = start;
        while i < items[id].nodes.len() && is_type(items[id].nodes[i].kind) {
            let index = check_base(items,id,items[id].nodes[i],i == start,self.parents[id] != items.len(),constants,errors);
            if errors.len() > 0 { return; }
            if index != items.len() { self.parents[id] = index; self.edges[id] = i; }
            i += 1;
        }
        let base = self.parents[id];
        if base < items.len() { self.visit(items,base,depth+1,constants,errors); }
        var seen: Array<String> = [];
        while i < items[id].nodes.len() && errors.len() == 0 {
            let k = items[id].nodes[i].kind;
            if k == 26 || k == 54 || k == 55 {
                if contains(seen,items[id].nodes[i].names[0]) {
                    error(errors,items[id].nodes[i].span,"E0301","duplicate aggregate member");
                    return;
                }
                seen.push(copy_name(items[id].nodes[i].names[0]));
                if k != 55 { check_member(items,self.parents,self.edges,id,items[id].nodes[i],constants,errors); }
            }
            i += 1;
        }
        self.state[id] = 2;
    }
}

pub fn validate(items: Array<ModuleDecl>, var errors: Array<Diagnostic>) {
    var constants = Values.new();
    evaluate(items,constants,errors);
    if errors.len() != 0 { return; }
    var ids: Array<usize> = [];
    var i: usize = 0;
    while i < items.len() {
        let tag = items[i].node_tag;
        if tag == 10 || aggregate(tag) {
            if lookup(items,items[i].name,false) != i {
                error(errors,items[i].span,"E0301","duplicate type declaration");
                return;
            }
            if tag != 10 { order(items,ids,i); }
        }
        i += 1;
    }
    var graph = Hierarchy.new(items.len());
    i = 0;
    while i < ids.len() && errors.len() == 0 { graph.visit(items,ids[i],0,constants,errors); i += 1; }
}
