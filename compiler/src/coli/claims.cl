use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.diagnostic.{Diagnostic,DiagnosticNote};
use crate.expressions.{copy_name,copy_node};
use crate.loader.{site,contains};
use crate.signatures.{Bindings,generic_count,parent,signature,equal};
use crate.constants.Values;
use crate.captures.header;

fn scalar(name: String, start: usize, end: usize): bool {
    if end-start==4 && name.at(start)==98 && name.at(start+1)==111 && name.at(start+2)==111 && name.at(start+3)==108 { return true; }
    if end<=start+1 || (name.at(start)!=105 && name.at(start)!=117) { return false; }
    if end==start+2 { return name.at(start+1)==56; }
    if end!=start+3 { return false; }
    let a = name.at(start+1);
    let b = name.at(start+2);
    return (a==49 && b==54) || (a==51 && b==50) || (a==54 && b==52);
}

// Compiler-generated shared handles contain either a scalar suffix or
// alternating field paths and scalar names delimited by dollar signs.
pub fn shared_payload(name: String): bool {
    if name.len()<=8 { return false; }
    if name.at(8)!=36 { return scalar(name,8,name.len()); }
    var i: usize = 8;
    var fields: usize = 0;
    while i < name.len() {
        i += 1;
        while i < name.len() && name.at(i)!=36 { i += 1; }
        if i==name.len() { return false; }
        i += 1;
        let start = i;
        while i < name.len() && name.at(i)!=36 { i += 1; }
        if !scalar(name,start,i) { return false; }
        fields += 1;
    }
    return fields>0;
}

fn lookup(items: Array<ModuleDecl>, tag: u8, name: String): usize {
    var i: usize = 0;
    while i < items.len() {
        if items[i].node_tag==tag && items[i].name.equals(name) { return i; }
        i += 1;
    }
    return items.len();
}

fn normalized(f: SyntaxNode, skip: usize, bindings: Bindings): SyntaxNode {
    var result = header(f);
    var i = skip;
    while i < f.children.len() && f.children[i].kind!=30 {
        if f.children[i].kind==27 && (f.children[i].flags & 2)!=0 {
            var receiver = header(f.children[i]);
            receiver.children.push(copy_node(f.children[i].children[0]));
            result.children.push(receiver);
        } else { result.children.push(copy_node(f.children[i])); }
        i += 1;
    }
    return crate.instantiation.method(result,bindings);
}

fn check(items: Array<ModuleDecl>, owner: ModuleDecl, outer: Bindings, edge: SyntaxNode, required: SyntaxNode,
         bindings: Bindings, constants: Values, var errors: Array<Diagnostic>) {
    let name = crate.environment.qualified(owner.name,required.names[0]);
    let id = lookup(items,12,name);
    if id == items.len() {
        var message = String.new("missing interface method '");
        message.append_string(required.names[0]);
        message.append("'");
        var d = Diagnostic.new("E0401",message,site(edge.span));
        d.notes.push(DiagnosticNote.new(site(required.span),String.new("required by this interface declaration")));
        errors.push(d);
        return;
    }
    let actual = normalized(items[id].nodes[0],generic_count(owner.nodes),outer);
    if items[id].hidden {
        errors.push(Diagnostic.new("E0401",String.new("interface implementation method must be public"),site(actual.span)));
    } else if (actual.flags & 1)!=0 && (required.flags & 1)==0 {
        errors.push(Diagnostic.new("E0401",String.new("async implementation cannot satisfy a synchronous interface method"),site(actual.span)));
    } else if generic_count(actual.children)!=generic_count(required.children) {
        errors.push(Diagnostic.new("E0401",String.new("interface method generic parameter count differs"),site(actual.span)));
    } else {
        let expected = normalized(required,0,bindings);
        let empty = Values.new();
        let a = signature(expected,owner,constants);
        let b = signature(actual,owner,constants);
        if !equal(a,b,empty,errors) {
            var d = Diagnostic.new("E0401",String.new("interface method signature or receiver mode differs"),site(actual.span));
            d.notes.push(DiagnosticNote.new(site(required.span),String.new("required interface signature is declared here")));
            errors.push(d);
        }
    }
}

pub fn implementation(items: Array<ModuleDecl>, owner: ModuleDecl, outer: Bindings, constants: Values,
                      var errors: Array<Diagnostic>) {
    let first = generic_count(owner.nodes);
    var edges: Array<String> = [];
    var i = first;
    while i < owner.nodes.len() && owner.nodes[i].kind==1 {
        let edge = outer.apply(owner.nodes[i],false);
        let name = crate.poly_types.name_of(edge);
        if contains(edges,name) {
            errors.push(Diagnostic.new("E0401",String.new("duplicate interface implementation"),site(edge.span)));
            return;
        }
        edges.push(name);
        i += 1;
    }
    i = first;
    while i < owner.nodes.len() && owner.nodes[i].kind==1 && errors.len()==0 {
        let edge = outer.apply(owner.nodes[i],false);
        let id = lookup(items,13,edge.names[0]);
        if id < items.len() {
            let bindings = parent(items[id],edge,constants,errors);
            var j = generic_count(items[id].nodes);
            while j < items[id].nodes.len() && errors.len()==0 {
                check(items,owner,outer,edge,items[id].nodes[j],bindings,constants,errors);
                j += 1;
            }
        }
        i += 1;
    }
}

pub fn declarations(items: Array<ModuleDecl>, var errors: Array<Diagnostic>) {
    var names: Array<String> = [];
    var i: usize = 0;
    while i < items.len() {
        let k = items[i].node_tag;
        if k==13 || k==14 || k==15 || k==19 || k==10 {
            if contains(names,items[i].name) {
                errors.push(Diagnostic.new("E0400",String.new("duplicate interface/type declaration"),site(items[i].span)));
                return;
            }
            names.push(copy_name(items[i].name));
        }
        if k==13 {
            interface_types(items,items[i],errors);
            if errors.len()!=0 { return; }
            var methods: Array<String> = [];
            var j = generic_count(items[i].nodes);
            while j < items[i].nodes.len() {
                if contains(methods,items[i].nodes[j].names[0]) {
                    errors.push(Diagnostic.new("E0400",String.new("duplicate interface method"),site(items[i].nodes[j].span)));
                    return;
                }
                methods.push(copy_name(items[i].nodes[j].names[0]));
                j += 1;
            }
        }
        i += 1;
    }
}

// Resolve the declared edge on the argument itself. Having methods with
// compatible names alone does not satisfy an explicit generic constraint.
fn require(items: Array<ModuleDecl>, source: SyntaxNode, ty: crate.value_types.ValueType,
           bound: SyntaxNode, constants: Values, registry: crate.nominals.Registry,
           assumptions: Array<SyntaxNode>, var errors: Array<Diagnostic>) {
    if bound.kind!=1 || bound.names.len()!=1 {
        errors.push(Diagnostic.new("E0400",String.new("constraint must name an interface, Clone, Copy or Plain"),site(bound.span)));
        return;
    }
    if bound.children.len()==0 && bound.names[0].equals(String.new("Plain")) {
        if !registry.memory_type(ty.name,items) {
            errors.push(Diagnostic.new("E0373",String.new("generic argument does not satisfy Plain"),site(bound.span)));
        }
        return;
    }
    if bound.children.len()==0 && bound.names[0].equals(String.new("Copy")) {
        if !ty.explicit { errors.push(Diagnostic.new("E0373",String.new("generic argument does not satisfy Copy"),site(bound.span))); }
        return;
    }
    if bound.children.len()==0 && bound.names[0].equals(String.new("Clone")) {
        // Inference can supply a canonical name in place of the
        // original array syntax. The resolved shape is authoritative.
        let product = registry.shape(ty.name);
        if !ty.copyable || (product<registry.products.len() && registry.products[product].array) {
            errors.push(Diagnostic.new("E0373",String.new("generic argument does not satisfy Clone"),site(bound.span)));
        }
        return;
    }
    if lookup(items,13,bound.names[0])==items.len() {
        var message = String.new("unknown interface '");
        message.append_string(bound.names[0]);
        message.append("'");
        errors.push(Diagnostic.new("E0400",message,site(bound.span)));
        return;
    }
    // An opaque audit parameter only implements its declared bounds.
    // This also covers forwarding the same parameter through recursion.
    var parameter: usize = 0;
    while parameter<assumptions.len() {
        if assumptions[parameter].names[0].equals(ty.name) {
            var edge: usize = 0;
            while edge<assumptions[parameter].children.len() {
                if equal(assumptions[parameter].children[edge],bound,constants,errors) { return; }
                edge += 1;
            }
        }
        parameter += 1;
    }
    if source.kind==1 && source.names.len()==1 {
        var i: usize = 0;
        while i < items.len() {
            let k = items[i].node_tag;
            if (k==14 || k==15 || k==19) && items[i].name.equals(source.names[0]) {
                let table = parent(items[i],source,constants,errors);
                var j = generic_count(items[i].nodes);
                while j < items[i].nodes.len() && items[i].nodes[j].kind==1 && errors.len()==0 {
                    let actual = table.apply(items[i].nodes[j],false);
                    if equal(actual,bound,constants,errors) { return; }
                    j += 1;
                }
                break;
            }
            i += 1;
        }
    }
    if errors.len()==0 {
        var message = String.new("type does not explicitly implement interface '");
        message.append_string(bound.names[0]);
        message.append("'");
        errors.push(Diagnostic.new("E0402",message,site(bound.span)));
    }
}

pub fn constraints(items: Array<ModuleDecl>, parameters: Array<SyntaxNode>, bindings: Bindings,
                   types: Array<crate.value_types.ValueType>, registry: crate.nominals.Registry,
                   assumptions: Array<SyntaxNode>, var errors: Array<Diagnostic>) {
    var i: usize = 0;
    var index: usize = 0;
    while i < generic_count(parameters) && errors.len()==0 {
        if parameters[i].kind==4 {
            let count = parameters[i].children.len() - (parameters[i].flags as usize);
            if count!=0 {
                let parameter = crate.captures.named(1,parameters[i].names[0],parameters[i].span);
                let source = bindings.apply(parameter,false);
                var j: usize = 0;
                while j < count && errors.len()==0 {
                    let bound = bindings.apply(parameters[i].children[j],false);
                    require(items,source,types[index],bound,registry.constants,registry,assumptions,errors);
                    j += 1;
                }
            }
            index += 1;
        }
        i += 1;
    }
}

// Interface signatures are checked even if no concrete implementation
// or method call ever requests them. A default sees earlier parameters.
fn declared(items: Array<ModuleDecl>, scope: Array<String>, node: SyntaxNode, var errors: Array<Diagnostic>) {
    if errors.len()!=0 || node.kind==30 || node.kind==28 { return; }
    if node.kind==1 && node.names.len()==1 {
        let name = node.names[0];
        let builtin = crate.value_types.primitive(node);
        if builtin.name.len()==0 && !contains(scope,name) && !name.equals(String.new("Task")) &&
           !name.equals(String.new("$dyn")) && lookup(items,13,name)==items.len() &&
           crate.nominals.definition(items,name)==items.len() {
            errors.push(Diagnostic.new("E0900",String.new("named type resolution is not implemented yet"),site(node.span)));
            return;
        }
    }
    var i: usize = if node.kind==27 {1} else {0};
    while i<node.children.len() && errors.len()==0 {
        if crate.signatures.is_type(node.children[i].kind) { declared(items,scope,node.children[i],errors); }
        i += 1;
    }
}

fn parameters(items: Array<ModuleDecl>, nodes: Array<SyntaxNode>, var scope: Array<String>, var errors: Array<Diagnostic>) {
    var i: usize = 0;
    while i<generic_count(nodes) && errors.len()==0 {
        let node = nodes[i];
        if node.kind==4 {
            var j: usize = 0;
            while j+(node.flags as usize)<node.children.len() {
                let bound = node.children[j];
                if bound.kind==1 && bound.names.len()==1 && !bound.names[0].equals(String.new("Copy")) &&
                   !bound.names[0].equals(String.new("Clone")) && !bound.names[0].equals(String.new("Plain")) &&
                   lookup(items,13,bound.names[0])==items.len() {
                    var message = String.new("unknown interface '");
                    message.append_string(bound.names[0]);
                    message.append("'");
                    errors.push(Diagnostic.new("E0400",message,site(bound.span)));
                    return;
                }
                j += 1;
            }
            if node.flags!=0 { declared(items,scope,node.children[j],errors); }
        }
        scope.push(copy_name(node.names[0]));
        i += 1;
    }
}

fn interface_types(items: Array<ModuleDecl>, definition: ModuleDecl, var errors: Array<Diagnostic>) {
    var scope: Array<String> = [];
    parameters(items,definition.nodes,scope,errors);
    let count = scope.len();
    var i = count;
    while i<definition.nodes.len() && errors.len()==0 {
        let method = definition.nodes[i];
        parameters(items,method.children,scope,errors);
        var j = generic_count(method.children);
        while j<method.children.len() && errors.len()==0 {
            declared(items,scope,method.children[j],errors);
            j += 1;
        }
        while scope.len()>count { scope.pop(); }
        i += 1;
    }
}
