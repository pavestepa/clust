// Lower the concrete parent into the final owned field. The lexical owner
// and actual receiver stay distinct in each inherited implementation.
use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.captures.{named,header};
use crate.diagnostic.{Diagnostic,append_number};
use crate.loader.{site,contains,before};
use crate.expressions.{copy_node,copy_name};
use crate.signatures.{generic_count,is_type,parent};
use crate.environment.generated;
use crate.constants.{Values,evaluate};
use crate.base_calls.{helper,rewrite,call,arguments};
use crate.closures.copy_item;

fn class_id(items: Array<ModuleDecl>, edge: SyntaxNode): usize {
    if edge.kind != 1 || edge.names.len()!=1 { return items.len(); }
    var i: usize = 0;
    while i < items.len() {
        let tag = items[i].node_tag;
        if (tag == 14 || tag == 15) && items[i].name.equals(edge.names[0]) { return i; }
        i += 1;
    }
    return items.len();
}

fn uniform(actual: ModuleDecl, base: ModuleDecl, ty: SyntaxNode): bool {
    let count = generic_count(actual.nodes);
    if generic_count(base.nodes)!=count || ty.children.len()!=count { return false; }
    var i: usize = 0;
    while i < count {
        let k = ty.children[i].kind;
        if k != 1 && !(k == 11 && actual.nodes[i].kind==5) { return false; }
        if ty.children[i].children.len()!=0 || ty.children[i].names.len()!=1 ||
            !ty.children[i].names[0].equals(actual.nodes[i].names[0]) { return false; }
        i += 1;
    }
    return true;
}

fn first_member(nodes: Array<SyntaxNode>): usize {
    var i = generic_count(nodes);
    while i < nodes.len() && is_type(nodes[i].kind) { i += 1; }
    return i;
}

fn append_generics(nodes: Array<SyntaxNode>, var out: Array<SyntaxNode>) {
    var i: usize = 0;
    while i < nodes.len() && (nodes[i].kind==4 || nodes[i].kind==5) {
        out.push(copy_node(nodes[i]));
        i += 1;
    }
}

fn implementation(items: Array<ModuleDecl>, bases: Array<usize>, id: usize, owner: usize, method: SyntaxNode,
                  var errors: Array<Diagnostic>): ModuleDecl {
    let name = helper(items[owner].name,items[id].name,method.names[0],(method.flags & 4)!=0);
    var f = SyntaxNode.new(26,site(method.span));
    f.flags = method.flags & 243;
    append_generics(items[id].nodes,f.children);
    var i: usize = 0;
    while i < method.children.len() {
        if method.children[i].kind==30 {
            f.children.push(rewrite(items,bases,owner,id,false,method.children[i],errors));
        } else {
            var part = copy_node(method.children[i]);
            if part.kind==27 && (part.flags & 2)!=0 {
                var ty = named(1,items[id].name,part.span);
                arguments(items[id].nodes,ty);
                part.children.push(ty);
            }
            f.children.push(part);
        }
        i += 1;
    }
    var nodes: Array<SyntaxNode> = [];
    nodes.push(f);
    return generated(12,name,nodes,method.span);
}

fn forward(owner: String, actual: ModuleDecl, method: SyntaxNode): SyntaxNode {
    var result = header(method);
    var params: Array<SyntaxNode> = [];
    var types = SyntaxNode.new(49,site(method.span));
    arguments(actual.nodes,types);
    arguments(method.children,types);
    var i: usize = 0;
    while i < method.children.len() {
        let k = method.children[i].kind;
        if k==27 {
            var param = header(method.children[i]);
            let receiver = (param.flags & 2) != 0;
            var name = if receiver { String.new("this") } else { String.new("$argument") };
            if !receiver { append_number(name,params.len()); }
            var pattern = named(28,name,param.span);
            pattern.flags = param.flags;
            param.children.push(pattern);
            if method.children[i].children.len()>1 { param.children.push(copy_node(method.children[i].children[1])); }
            params.push(named(11,name,param.span));
            result.children.push(param);
        } else if k!=30 { result.children.push(copy_node(method.children[i])); }
        i += 1;
    }
    let name = helper(owner,actual.name,method.names[0],false);
    var ret = SyntaxNode.new(33,site(method.span));
    ret.children.push(call(name,types,params,method.span));
    var body = SyntaxNode.new(30,site(method.span));
    body.children.push(ret);
    result.children.push(body);
    return result;
}

class Inherited {
    owners: Array<usize>;
    methods: Array<SyntaxNode>;
    new() {
        let owners: Array<usize> = [];
        let methods: Array<SyntaxNode> = [];
        self.owners = owners;
        self.methods = methods;
    }

    pub fn add(var self, owner: usize, method: SyntaxNode) {
        var i: usize = 0;
        while i < self.methods.len() {
            if self.methods[i].names[0].equals(method.names[0]) {
                self.methods.set(i,copy_node(method));
                self.owners[i] = owner;
                return;
            }
            i += 1;
        }
        self.methods.push(copy_node(method));
        self.owners.push(owner);
    }

    pub fn wrappers(self, items: Array<ModuleDecl>, id: usize, own: Array<String>, var nodes: Array<SyntaxNode>) {
        var order: Array<usize> = [];
        var i: usize = 0;
        while i < self.methods.len() {
            if !contains(own,self.methods[i].names[0]) {
                var j = order.len();
                order.push(i);
                while j>0 && before(self.methods[i].names[0],self.methods[order[j-1]].names[0]) {
                    let old = order[j-1];
                    order[j] = old;
                    j -= 1;
                }
                order[j] = i;
            }
            i += 1;
        }
        i = 0;
        while i < order.len() {
            let j = order[i];
            nodes.push(forward(items[self.owners[j]].name,items[id],self.methods[j]));
            i += 1;
        }
    }
}

fn inherit(items: Array<ModuleDecl>, bases: Array<usize>, id: usize, constants: Values, var nodes: Array<SyntaxNode>,
           var helpers: Array<ModuleDecl>, var errors: Array<Diagnostic>) {
    let count = generic_count(items[id].nodes);
    let first = first_member(items[id].nodes);
    if !uniform(items[id],items[bases[id]],items[id].nodes[count]) {
        errors.push(Diagnostic.new("E0412",String.new("generic inheritance currently requires forwarding every class parameter in order to the base"),site(items[id].span)));
        return;
    }
    append_generics(items[id].nodes,nodes);
    var i = count+1;
    while i < first { nodes.push(copy_node(items[id].nodes[i])); i += 1; }
    var members: Array<SyntaxNode> = [];
    var own: Array<String> = [];
    while i < items[id].nodes.len() && errors.len() == 0 {
        let k = items[id].nodes[i].kind;
        if k == 26 { own.push(copy_name(items[id].nodes[i].names[0])); }
        if k == 26 || k == 30 || k == 52 {
            members.push(rewrite(items,bases,id,id,k==52,items[id].nodes[i],errors));
        } else { members.push(copy_node(items[id].nodes[i])); }
        i += 1;
    }
    var chain: Array<usize> = [];
    var ancestor = bases[id];
    while ancestor != items.len() { chain.push(ancestor); ancestor = bases[ancestor]; }
    var inherited = Inherited.new();
    var edge = SyntaxNode.new(1,site(items[id].span));
    arguments(items[id].nodes,edge);
    i = chain.len();
    while i > 0 && errors.len()==0 {
        i -= 1;
        let owner = chain[i];
        let bindings = parent(items[owner],edge,constants,errors);
        var j = generic_count(items[owner].nodes);
        while j < items[owner].nodes.len() && errors.len()==0 {
            let kind = items[owner].nodes[j].kind;
            if kind == 1 && class_id(items,items[owner].nodes[j]) == items.len() {
                let ty = bindings.apply(items[owner].nodes[j],false);
                var index = count;
                while index < nodes.len() && !crate.environment.same_type(nodes[index],ty) { index += 1; }
                if index == nodes.len() { nodes.push(ty); }
            } else if kind == 26 {
                let method = crate.instantiation.method(items[owner].nodes[j],bindings);
                helpers.push(implementation(items,bases,id,owner,method,errors));
                if (method.flags & 4)==0 { inherited.add(owner,method); }
            }
            j += 1;
        }
    }
    i = 0;
    while i < members.len() { nodes.push(copy_node(members[i])); i += 1; }
    var field = named(54,String.new("$base"),items[id].span);
    field.children.push(copy_node(items[id].nodes[count]));
    nodes.push(field);
    inherited.wrappers(items,id,own,nodes);
}

pub fn prepare(items: Array<ModuleDecl>, var output: Array<ModuleDecl>, var errors: Array<Diagnostic>) {
    var bases: Array<usize> = [];
    var helpers: Array<ModuleDecl> = [];
    var i: usize = 0;
    var any = false;
    while i < items.len() {
        var index = items.len();
        if items[i].node_tag == 14 {
            let start = generic_count(items[i].nodes);
            if start < items[i].nodes.len() { index = class_id(items,items[i].nodes[start]); }
        }
        if index < items.len() { any = true; }
        bases.push(index);
        i += 1;
    }
    var constants = Values.new();
    if any { evaluate(items,constants,errors); }
    i = 0;
    while i < items.len() && errors.len()==0 {
        var nodes: Array<SyntaxNode> = [];
        if bases[i] != items.len() { inherit(items,bases,i,constants,nodes,helpers,errors); }
        else {
            var j: usize = 0;
            while j < items[i].nodes.len() { nodes.push(copy_node(items[i].nodes[j])); j += 1; }
        }
        output.push(copy_item(items[i],nodes));
        i += 1;
    }
    i = 0;
    while i < helpers.len() && errors.len()==0 {
        var nodes: Array<SyntaxNode> = [];
        nodes.push(copy_node(helpers[i].nodes[0]));
        output.push(copy_item(helpers[i],nodes));
        i += 1;
    }
}
