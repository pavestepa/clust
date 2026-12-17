use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.captures.named;
use crate.diagnostic.Diagnostic;
use crate.expressions.{copy_node,copy_name};
use crate.loader.{site,contains,before};
use crate.constants.{Values,evaluate,order};
use crate.signatures.{generic_count,parent};
use crate.environment.generated;
use crate.poly_types.{dynamic,prefixed,name_of,rewrite};
use crate.dispatch.Family;

fn class_type(tag: u8): bool { return tag==14 || tag==15; }

fn lookup(items: Array<ModuleDecl>, name: String, signature: bool): usize {
    var i: usize = 0;
    while i < items.len() {
        let eligible = if signature { items[i].node_tag==13 } else { class_type(items[i].node_tag) };
        if eligible && items[i].name.equals(name) { return i; }
        i += 1;
    }
    return items.len();
}

fn requests(node: SyntaxNode, var names: Array<String>, var types: Array<SyntaxNode>) {
    if dynamic(node) {
        let name = prefixed("$dyn$",name_of(node.children[0]));
        var index: usize = 0;
        while index < names.len() && !names[index].equals(name) { index += 1; }
        if index==names.len() {
            names.push(name);
            types.push(copy_node(node.children[0]));
        } else { types.set(index,copy_node(node.children[0])); }
    }
    var i: usize = 0;
    while i < node.children.len() { requests(node.children[i],names,types); i += 1; }
}

fn forwarded(nodes: Array<SyntaxNode>, ty: SyntaxNode): bool {
    if generic_count(nodes)!=ty.children.len() { return false; }
    var i: usize = 0;
    while i < ty.children.len() {
        if (ty.children[i].kind!=1 && ty.children[i].kind!=11) || ty.children[i].names.len()!=1 ||
           ty.children[i].children.len()!=0 || !ty.children[i].names[0].equals(nodes[i].names[0]) { return false; }
        i += 1;
    }
    return true;
}

fn discover(item: ModuleDecl, ty: SyntaxNode, var family: Family) {
    let count = generic_count(item.nodes);
    var i = count;
    while i < item.nodes.len() && item.nodes[i].kind==1 {
        if item.nodes[i].names.len()==1 && item.nodes[i].names[0].equals(ty.names[0]) {
            if (count==0 && name_of(item.nodes[i]).equals(name_of(ty))) ||
               (count!=0 && count==ty.children.len() && forwarded(item.nodes,item.nodes[i])) {
                var target = named(1,item.name,ty.span);
                if count>0 {
                    var j: usize = 0;
                    while j < ty.children.len() { target.children.push(copy_node(ty.children[j])); j += 1; }
                }
                family.targets.push(target);
                return;
            }
        }
        i += 1;
    }
}

fn obligation(item: ModuleDecl, name: String, request: SyntaxNode, verify: bool): ModuleDecl {
    var f = SyntaxNode.new(26,site(request.span));
    if !verify {
        var i: usize = 0;
        while i < generic_count(item.nodes) { f.children.push(copy_node(item.nodes[i])); i += 1; }
    }
    f.children.push(SyntaxNode.new(2,site(request.span)));
    var body = SyntaxNode.new(30,site(request.span));
    var key = copy_name(name);
    if verify {
        key.append("$verify");
        var target = copy_name(name);
        target.append("$bounds");
        var stmt = SyntaxNode.new(31,site(request.span));
        var call = SyntaxNode.new(50,site(request.span));
        var types = SyntaxNode.new(49,site(request.span));
        var i: usize = 0;
        while i < request.children.len() { types.children.push(copy_node(request.children[i])); i += 1; }
        types.children.push(named(11,target,request.span.synthetic(10)));
        call.children.push(types);
        stmt.children.push(call);
        body.children.push(stmt);
    } else { key.append("$bounds"); }
    f.children.push(body);
    var nodes: Array<SyntaxNode> = [];
    nodes.push(f);
    return generated(12,key,nodes,request.span);
}

fn dynamic_root(roots: Array<String>, items: Array<ModuleDecl>, classes: Array<usize>, ty: SyntaxNode, name: String, constants: Values,
                var obligations: Array<ModuleDecl>, var families: Array<Family>, var errors: Array<Diagnostic>) {
    if ty.kind!=1 || ty.names.len()!=1 {
        errors.push(Diagnostic.new("E0403",String.new("dyn requires an interface type"),site(ty.span)));
        return;
    }
    let id = lookup(items,ty.names[0],true);
    if id == items.len() {
        errors.push(Diagnostic.new("E0403",String.new("dyn requires a declared interface"),site(ty.span)));
        return;
    }
    let empty: Array<SyntaxNode> = [];
    var family = Family.new(copy_name(name),site(items[id].span),empty);
    let count = generic_count(items[id].nodes);
    var i = count;
    while i < items[id].nodes.len() {
        if items[id].nodes[i].children[0].kind!=27 || (items[id].nodes[i].children[0].flags & 2)==0 {
            errors.push(Diagnostic.new("E0403",String.new("dynamic interface requires nongeneric instance methods"),site(ty.span)));
            return;
        }
        i += 1;
    }
    if i > count {
        let bindings = parent(items[id],ty,constants,errors);
        if errors.len()!=0 { return; }
        i = count;
        while i < items[id].nodes.len() {
            family.exposed.push(crate.instantiation.method(items[id].nodes[i],bindings));
            i += 1;
        }
    }
    if count>0 {
        obligations.push(obligation(items[id],name,ty,false));
        obligations.push(obligation(items[id],name,ty,true));
    }
    i = 0;
    while i < classes.len() { discover(items[classes[i]],ty,family); i += 1; }
    nest(family,roots);
    families.push(family);
}

fn concrete_root(roots: Array<String>, items: Array<ModuleDecl>, classes: Array<usize>, bases: Array<usize>, id: usize, var families: Array<Family>) {
    let name = copy_name(items[id].name);
    let span = site(items[id].span);
    var parameters: Array<SyntaxNode> = [];
    var g: usize = 0;
    while g < generic_count(items[id].nodes) {
        parameters.push(copy_node(items[id].nodes[g]));
        g += 1;
    }
    var family = Family.new(name,span,parameters);
    var i: usize = 0;
    while i < classes.len() {
        var cursor = classes[i];
        while cursor!=items.len() && cursor!=id { cursor = bases[cursor]; }
        if cursor==id {
            let target = family.instance(items[classes[i]].name);
            family.targets.push(target);
        }
        i += 1;
    }
    i = 0;
    while i < items[id].nodes.len() {
        if items[id].nodes[i].kind==26 && (items[id].nodes[i].flags & 4)==0 {
            let j = generic_count(items[id].nodes[i].children);
            if items[id].nodes[i].children[j].kind==27 && (items[id].nodes[i].children[j].flags & 2)!=0 {
                family.exposed.push(copy_node(items[id].nodes[i]));
            }
        }
        i += 1;
    }
    nest(family,roots);
    families.push(family);
}

fn nest(var family: Family, roots: Array<String>) {
    let n = family.targets.len();
    var i: usize = 0;
    while i < n {
        if !family.targets[i].names[0].equals(family.name) && contains(roots,family.targets[i].names[0]) {
            var nested = copy_node(family.targets[i]);
            nested.names.set(0,prefixed("$poly$",family.targets[i].names[0]));
            family.targets.push(nested);
        }
        i += 1;
    }
}

fn emit(family: Family, items: Array<ModuleDecl>, roots: Array<String>, bases: Array<usize>, constants: Values,
        var output: Array<ModuleDecl>, var errors: Array<Diagnostic>) {
    family.payload(output);
    var i: usize = 0;
    while i < family.exposed.len() {
        output.push(family.emit(family.exposed[i],String.new(""),0,roots));
        i += 1;
    }
    var owner = lookup(items,family.name,false);
    var edge = SyntaxNode.new(1,site(family.span));
    crate.base_calls.arguments(family.generics,edge);
    while owner < items.len() && errors.len()==0 {
        i = 0;
        while i < items[owner].nodes.len() && errors.len()==0 {
            if items[owner].nodes[i].kind==54 && (items[owner].nodes[i].flags & 1)==0 {
                let bindings = parent(items[owner],edge,constants,errors);
                if items[owner].nodes[i].names[0].at(0)!=36 {
                    let ty = bindings.apply(items[owner].nodes[i].children[0],false);
                    family.accessors(items[owner].nodes[i].names[0],ty,roots,output);
                }
            }
            i += 1;
        }
        owner = bases[owner];
    }
}

pub fn prepare(items: Array<ModuleDecl>, var output: Array<ModuleDecl>, var errors: Array<Diagnostic>) {
    var constants = Values.new();
    evaluate(items,constants,errors);
    if errors.len()!=0 { return; }
    var classes: Array<usize> = [];
    var bases: Array<usize> = [];
    var names: Array<String> = [];
    var types: Array<SyntaxNode> = [];
    var roots: Array<String> = [];
    var families: Array<Family> = [];
    var obligations: Array<ModuleDecl> = [];
    var i: usize = 0;
    while i < items.len() {
        let concrete = class_type(items[i].node_tag);
        if concrete { order(items,classes,i); }
        var base = items.len();
        var j: usize = 0;
        while j < items[i].nodes.len() {
            requests(items[i].nodes[j],names,types);
            if concrete && items[i].nodes[j].kind==54 && items[i].nodes[j].names[0].equals(String.new("$base")) {
                base = lookup(items,items[i].nodes[j].children[0].names[0],false);
            }
            j += 1;
        }
        if base < items.len() && !contains(roots,items[base].name) { roots.push(copy_name(items[base].name)); }
        bases.push(base);
        i += 1;
    }
    i = 0;
    while i < names.len() && errors.len()==0 {
        dynamic_root(roots,items,classes,types[i],names[i],constants,obligations,families,errors);
        roots.push(copy_name(names[i]));
        i += 1;
    }
    if errors.len()!=0 { return; }
    i = 0;
    while i < classes.len() {
        if contains(roots,items[classes[i]].name) { concrete_root(roots,items,classes,bases,classes[i],families); }
        i += 1;
    }
    var sorted: Array<usize> = [];
    i = 0;
    while i < obligations.len() { order(obligations,sorted,i); i += 1; }
    i = 0;
    while i < items.len() { output.push(rewrite(items[i],roots)); i += 1; }
    i = 0;
    while i < sorted.len() { output.push(rewrite(obligations[sorted[i]],roots)); i += 1; }
    var indices: Array<usize> = [];
    i = 0;
    while i < families.len() {
        indices.push(i);
        var j = i;
        while j>0 && before(families[i].name,families[indices[j-1]].name) {
            let previous = indices[j-1];
            indices[j] = previous;
            j -= 1;
        }
        indices[j] = i;
        i += 1;
    }
    i = 0;
    while i < indices.len() && errors.len()==0 {
        emit(families[indices[i]],items,roots,bases,constants,output,errors);
        i += 1;
    }
}
