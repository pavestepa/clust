// Specialize an inherited signature one edge at a time. Method type and
// constant parameters get canonical names before class substitution, so a
// derived class can reuse the same spelling without capturing the binder.
use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.captures.{named,header};
use crate.constants.{Values,number_node};
use crate.loader.site;
use crate.expressions.{copy_node,copy_name};
use crate.diagnostic.{Diagnostic,append_number};

pub fn generic_count(nodes: Array<SyntaxNode>): usize {
    var n: usize = 0;
    while n < nodes.len() && (nodes[n].kind == 4 || nodes[n].kind == 5) { n += 1; }
    return n;
}

pub fn is_type(kind: u8): bool {
    return kind == 1 || kind == 2 || kind == 3 || kind == 9 || kind == 58;
}

pub class Bindings {
    names: Array<String>;
    replacements: Array<SyntaxNode>;
    new() {
        let names: Array<String> = [];
        let replacements: Array<SyntaxNode> = [];
        self.names = names;
        self.replacements = replacements;
    }

    pub fn add(var self, name: String, replacement: SyntaxNode) {
        self.names.push(copy_name(name));
        self.replacements.push(replacement);
    }

    pub fn apply(self, node: SyntaxNode, argument: bool): SyntaxNode {
        let k = node.kind;
        if (k == 1 || k == 11) && node.names.len() == 1 && node.children.len() == 0 {
            var j = self.names.len();
            while j > 0 {
                j -= 1;
                if self.names[j].equals(node.names[0]) &&
                    (argument || (k == 1) == is_type(self.replacements[j].kind)) {
                    var value = copy_node(self.replacements[j]);
                    if k == 1 && (node.flags & 8) != 0 { value.flags = value.flags | 8; }
                    return value;
                }
            }
        }
        var result = header(node);
        var i: usize = 0;
        while i < node.children.len() {
            result.children.push(self.apply(node.children[i],k == 1));
            i += 1;
        }
        return result;
    }
}

fn lexical(scope: Array<SyntaxNode>, constants: Values, anchor: SyntaxNode): Bindings {
    var table = Bindings.new();
    let count = generic_count(scope);
    var i: usize = 0;
    while i < constants.names.len() {
        var j: usize = 0;
        while j < count && !scope[j].names[0].equals(constants.names[i]) { j += 1; }
        if j == count && constants.values[i].ty == 11 && constants.values[i].error == 0 {
            table.add(constants.names[i],number_node(constants.values[i],anchor.span));
        }
        i += 1;
    }
    return table;
}

pub fn parent(base: ModuleDecl, edge: SyntaxNode, constants: Values, var errors: Array<Diagnostic>): Bindings {
    var table = Bindings.new();
    let count = generic_count(base.nodes);
    if edge.children.len() > count {
        errors.push(Diagnostic.new("E0370",String.new("too many base class arguments"),site(edge.span)));
    }
    let module = lexical(base.nodes,constants,edge);
    var i: usize = 0;
    while i < count && errors.len() == 0 {
        let constant = base.nodes[i].kind == 5;
        if i >= edge.children.len() {
            if base.nodes[i].flags == 0 {
                let message = if constant { "missing base class const argument" } else { "missing base class type argument" };
                errors.push(Diagnostic.new("E0371",String.new(message),site(edge.span)));
                break;
            }
            let last = base.nodes[i].children.len()-1;
            let resolved = module.apply(base.nodes[i].children[last],false);
            let default_value = table.apply(resolved,false);
            table.add(base.nodes[i].names[0],default_value);
        } else if constant && edge.children[i].kind == 1 && edge.children[i].names.len() == 1 && edge.children[i].children.len() == 0 {
            table.add(base.nodes[i].names[0],named(11,edge.children[i].names[0],edge.children[i].span));
        } else if constant == is_type(edge.children[i].kind) {
            let message = if constant { "expected base class const argument" } else { "expected base class type argument" };
            errors.push(Diagnostic.new("E0370",String.new(message),site(edge.span)));
        } else {
            table.add(base.nodes[i].names[0],copy_node(edge.children[i]));
        }
        i += 1;
    }
    return table;
}

pub fn signature(method: SyntaxNode, owner: ModuleDecl, constants: Values): SyntaxNode {
    var table = lexical(owner.nodes,constants,method);
    let count = generic_count(method.children);
    var i: usize = 0;
    while i < count {
        let constant = method.children[i].kind == 5;
        var name = if constant { String.new("#const") } else { String.new("#type") };
        append_number(name,i);
        table.add(method.children[i].names[0],named(if constant { 11 } else { 1 },name,method.children[i].span));
        i += 1;
    }
    var key = SyntaxNode.new(26,site(method.span));
    i = 0;
    while i < method.children.len() {
        let k = method.children[i].kind;
        if k == 30 { break; }
        if k == 27 {
            var param = header(method.children[i]);
            if method.children[i].children.len()>1 {
                param.children.push(table.apply(method.children[i].children[1],false));
            }
            key.children.push(param);
        } else {
            let child = table.apply(method.children[i],false);
            key.children.push(child);
        }
        i += 1;
    }
    return key;
}

fn subset(a: SyntaxNode, b: SyntaxNode, empty: Values, var errors: Array<Diagnostic>): bool {
    let n = a.children.len() - (a.flags as usize);
    let m = b.children.len() - (b.flags as usize);
    var i: usize = 0;
    while i < n {
        var j: usize = 0;
        while j < m && !equal(a.children[i],b.children[j],empty,errors) { j += 1; }
        if j == m { return false; }
        i += 1;
    }
    return true;
}

pub fn equal(a: SyntaxNode, b: SyntaxNode, empty: Values, var errors: Array<Diagnostic>): bool {
    if errors.len() > 0 { return false; }
    if a.kind == 15 { return equal(a.children[0],b,empty,errors); }
    if b.kind == 15 { return equal(a,b.children[0],empty,errors); }
    if a.kind >= 10 && a.kind <= 25 && b.kind >= 10 && b.kind <= 25 {
        var ignored: Array<Diagnostic> = [];
        let left = empty.eval(a,11,ignored);
        let right = empty.eval(b,11,ignored);
        if left.error == 0 && right.error == 0 { return left.raw == right.raw; }
    }
    if a.kind != b.kind || a.flags != b.flags { return false; }
    if a.kind == 4 {
        if !subset(a,b,empty,errors) || !subset(b,a,empty,errors) { return false; }
        return a.flags == 0 || equal(a.children[a.children.len()-1],b.children[b.children.len()-1],empty,errors);
    }
    if a.children.len() != b.children.len() || a.names.len() != b.names.len() { return false; }
    var i: usize = 0;
    if a.kind != 5 {
        while i < a.names.len() {
            if !a.names[i].equals(b.names[i]) { return false; }
            i += 1;
        }
    }
    i = 0;
    while i < a.children.len() {
        if !equal(a.children[i],b.children[i],empty,errors) { return false; }
        i += 1;
    }
    return true;
}

pub fn compatible(items: Array<ModuleDecl>, ancestors: Array<usize>, edges: Array<usize>, child: usize,
                  owner: usize, base: SyntaxNode, method: SyntaxNode, constants: Values, var errors: Array<Diagnostic>): bool {
    if (method.flags & 1) != 0 && (base.flags & 1) == 0 { return false; }
    var chain: Array<usize> = [];
    var current = child;
    while current != owner {
        chain.push(current);
        current = ancestors[current];
    }
    var inherited = signature(base,items[owner],constants);
    var i = chain.len();
    while i > 0 {
        i -= 1;
        current = chain[i];
        let bindings = parent(items[ancestors[current]],items[current].nodes[edges[current]],constants,errors);
        let applied = bindings.apply(inherited,false);
        let module = lexical(items[current].nodes,constants,method);
        inherited = module.apply(applied,false);
    }
    let actual = signature(method,items[child],constants);
    let empty = Values.new();
    return equal(inherited,actual,empty,errors);
}
