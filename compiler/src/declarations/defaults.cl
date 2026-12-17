// Materialize interface defaults in name order. Each default is also
// checked independently against an abstract receiver in an audit function.
use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.captures.{named,header};
use crate.loader.{site,contains,before};
use crate.expressions.{copy_name,copy_node};
use crate.diagnostic.{Diagnostic,DiagnosticNote};
use crate.constants.{Values,evaluate,order};
use crate.signatures.{Bindings,generic_count,parent};
use crate.instantiation.method;
use crate.closures.copy_item;

fn has_body(node: SyntaxNode): bool {
    return node.kind == 26 && node.children.len()>0 && node.children[node.children.len()-1].kind == 30;
}

fn declaration(node: SyntaxNode): SyntaxNode {
    if !has_body(node) { return copy_node(node); }
    var result = header(node);
    var i: usize = 0;
    while i+1 < node.children.len() {
        result.children.push(copy_node(node.children[i]));
        i += 1;
    }
    return result;
}

fn instance(node: SyntaxNode): bool {
    let i = generic_count(node.children);
    return i < node.children.len() && node.children[i].kind == 27 && (node.children[i].flags & 2)!=0;
}

fn identical(a: SyntaxNode, b: SyntaxNode): bool {
    if a.kind != b.kind || a.flags != b.flags || a.span.source != b.span.source ||
       a.span.start != b.span.start || a.span.end != b.span.end ||
       a.children.len() != b.children.len() || a.names.len() != b.names.len() { return false; }
    var i: usize = 0;
    while i < a.names.len() {
        if !a.names[i].equals(b.names[i]) { return false; }
        i += 1;
    }
    i = 0;
    while i < a.children.len() {
        if !identical(a.children[i],b.children[i]) { return false; }
        i += 1;
    }
    return true;
}

class Candidates {
    functions: Array<SyntaxNode>;
    owners: Array<String>;
    new() {
        let functions: Array<SyntaxNode> = [];
        let owners: Array<String> = [];
        self.functions = functions;
        self.owners = owners;
    }

    pub fn collect(var self, definition: ModuleDecl, edge: SyntaxNode, explicit: Array<String>,
                   constants: Values, var errors: Array<Diagnostic>) {
        var i = generic_count(definition.nodes);
        while i < definition.nodes.len() && errors.len() == 0 {
            if has_body(definition.nodes[i]) && !contains(explicit,definition.nodes[i].names[0]) {
                let bindings = parent(definition,edge,constants,errors);
                if errors.len() != 0 { return; }
                let candidate = method(definition.nodes[i],bindings);
                var j: usize = 0;
                while j < self.functions.len() && !self.functions[j].names[0].equals(candidate.names[0]) { j += 1; }
                if j == self.functions.len() {
                    self.functions.push(candidate);
                    self.owners.push(copy_name(definition.name));
                } else if !self.owners[j].equals(definition.name) || !identical(self.functions[j],candidate) {
                    var message = String.new("ambiguous default method '");
                    message.append_string(candidate.names[0]);
                    message.append("'; declare an explicit implementation");
                    var d = Diagnostic.new("E0402",message,site(edge.span));
                    d.notes.push(DiagnosticNote.new(site(self.functions[j].span),String.new("another default implementation is declared here")));
                    errors.push(d);
                }
            }
            i += 1;
        }
    }

    pub fn append(self, var nodes: Array<SyntaxNode>, dispatch: bool) {
        var indices: Array<usize> = [];
        var i: usize = 0;
        while i < self.functions.len() {
            indices.push(i);
            var j = i;
            while j > 0 && before(self.functions[i].names[0],self.functions[indices[j-1]].names[0]) {
                let previous = indices[j-1];
                indices[j] = previous;
                j -= 1;
            }
            indices[j] = i;
            i += 1;
        }
        i = 0;
        while i < indices.len() {
            var f = copy_node(self.functions[indices[i]]);
            if dispatch && instance(f) { f.flags = f.flags | 8; }
            nodes.push(f);
            i += 1;
        }
    }
}

fn extend(items: Array<ModuleDecl>, definitions: Array<usize>, item: ModuleDecl, constants: Values,
          var nodes: Array<SyntaxNode>, var errors: Array<Diagnostic>) {
    var explicit: Array<String> = [];
    var i: usize = 0;
    while i < item.nodes.len() {
        if item.nodes[i].kind == 26 { explicit.push(copy_name(item.nodes[i].names[0])); }
        i += 1;
    }
    var candidates = Candidates.new();
    i = generic_count(item.nodes);
    while i < item.nodes.len() && item.nodes[i].kind == 1 && errors.len() == 0 {
        var j: usize = 0;
        while j < definitions.len() {
            if item.nodes[i].names.len()==1 && items[definitions[j]].name.equals(item.nodes[i].names[0]) {
                candidates.collect(items[definitions[j]],item.nodes[i],explicit,constants,errors);
                break;
            }
            j += 1;
        }
        i += 1;
    }
    candidates.append(nodes,item.node_tag != 19);
}

fn audit(definition: ModuleDecl, source: SyntaxNode): ModuleDecl {
    let count = generic_count(definition.nodes);
    var receiver = String.new("$default-self-");
    receiver.append_string(definition.name);
    var edge = named(1,definition.name,source.span);
    var bindings = Bindings.new();
    var f = SyntaxNode.new(26,site(source.span));
    f.flags = source.flags;
    var i: usize = 0;
    while i < count {
        let k: u8 = if definition.nodes[i].kind == 4 { 1 } else { 11 };
        let arg = named(k,definition.nodes[i].names[0],definition.nodes[i].span);
        bindings.add(definition.nodes[i].names[0],copy_node(arg));
        edge.children.push(arg);
        f.children.push(copy_node(definition.nodes[i]));
        i += 1;
    }
    var generic = named(4,receiver,source.span);
    generic.children.push(edge);
    f.children.push(generic);
    let instantiated = method(source,bindings);
    i = 0;
    while i < instantiated.children.len() {
        var part = copy_node(instantiated.children[i]);
        if part.kind == 27 && (part.flags & 2) != 0 { part.children.push(named(1,receiver,part.span)); }
        f.children.push(part);
        i += 1;
    }
    var name = String.new("$default$");
    name.append_string(definition.name);
    name.append("$");
    name.append_string(source.names[0]);
    var nodes: Array<SyntaxNode> = [];
    nodes.push(f);
    var output = crate.environment.generated(12,name,nodes,source.span);
    output.hidden = true;
    return output;
}

pub fn prepare(items: Array<ModuleDecl>, var output: Array<ModuleDecl>, var errors: Array<Diagnostic>) {
    var definitions: Array<usize> = [];
    var i: usize = 0;
    while i < items.len() {
        if items[i].node_tag == 13 { order(items,definitions,i); }
        i += 1;
    }
    var constants = Values.new();
    if definitions.len()>0 { evaluate(items,constants,errors); }
    i = 0;
    while i < items.len() && errors.len() == 0 {
        var nodes: Array<SyntaxNode> = [];
        let tag = items[i].node_tag;
        var j: usize = 0;
        while j < items[i].nodes.len() {
            if tag == 13 { nodes.push(declaration(items[i].nodes[j])); }
            else { nodes.push(copy_node(items[i].nodes[j])); }
            j += 1;
        }
        if tag == 14 || tag == 15 || tag == 19 { extend(items,definitions,items[i],constants,nodes,errors); }
        output.push(copy_item(items[i],nodes));
        i += 1;
    }
    i = 0;
    while i < definitions.len() && errors.len() == 0 {
        let id = definitions[i];
        var j = generic_count(items[id].nodes);
        while j < items[id].nodes.len() {
            if has_body(items[id].nodes[j]) { output.push(audit(items[id],items[id].nodes[j])); }
            j += 1;
        }
        i += 1;
    }
}
