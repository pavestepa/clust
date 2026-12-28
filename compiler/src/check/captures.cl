use core.string.String;
use crate.types.SyntaxNode;
use crate.source.Span;
use crate.expressions.{copy_name, copy_node};
use crate.modules.ModuleDecl;
use crate.loader.{site, before, contains};
use crate.diagnostic.append_number;

pub fn named(kind: u8, name: String, span: Span): SyntaxNode {
    var result = SyntaxNode.new(kind,site(span));
    result.names.push(copy_name(name));
    return result;
}

pub fn header(node: SyntaxNode): SyntaxNode {
    var result = SyntaxNode.new(node.kind,site(node.span));
    result.flags = node.flags;
    var i: usize = 0;
    while i < node.names.len() { result.names.push(copy_name(node.names[i])); i += 1; }
    return result;
}

pub class Local {
    pub name: String;
    pub ty: SyntaxNode;
    pub writable: bool;
    pub parameter: bool;
    pub helper: String;
    pub aliases: Array<String>;
    new(name: String, ty: SyntaxNode, writable: bool, parameter: bool, helper: String, aliases: Array<String>) {
        self.name = name;
        self.ty = ty;
        self.writable = writable;
        self.parameter = parameter;
        self.helper = helper;
        self.aliases = aliases;
    }
}

pub fn find(locals: Array<Local>, name: String): usize {
    var i = locals.len();
    while i > 0 {
        i -= 1;
        if locals[i].name.equals(name) { return i; }
    }
    return locals.len();
}

pub fn bind(var locals: Array<Local>, pattern: SyntaxNode, ty: SyntaxNode, writable: bool, parameter: bool) {
    if pattern.kind == 28 {
        let aliases: Array<String> = [];
        locals.push(Local.new(copy_name(pattern.names[0]),copy_node(ty),writable,parameter,String.new(""),aliases));
    } else {
        var i: usize = 0;
        while i < pattern.children.len() {
            bind(locals,pattern.children[i],SyntaxNode.new(0,site(pattern.span)),writable,parameter);
            i += 1;
        }
    }
}

fn bound_names(pattern: SyntaxNode, var names: Array<String>) {
    if pattern.kind == 28 { names.push(copy_name(pattern.names[0])); }
    var i: usize = 0;
    while i < pattern.children.len() { bound_names(pattern.children[i],names); i += 1; }
}

pub fn future(node: SyntaxNode, var names: Array<String>) {
    if node.kind == 11 { names.push(copy_name(node.names[0])); }
    if node.kind == 43 { names.push(copy_name(node.children[0].names[0])); }
    var i: usize = 0;
    while i < node.children.len() { future(node.children[i],names); i += 1; }
}

fn root(node: SyntaxNode): String {
    if node.kind == 11 { return copy_name(node.names[0]); }
    if node.kind == 18 || node.kind == 24 || node.kind == 15 { return root(node.children[0]); }
    return String.new("");
}

fn member(items: Array<ModuleDecl>, owner: String, name: String): SyntaxNode {
    var visited: Array<String> = [];
    return search(items,owner,name,visited,0);
}

fn search(items: Array<ModuleDecl>, owner: String, name: String, var visited: Array<String>, depth: usize): SyntaxNode {
    if contains(visited,owner) { return SyntaxNode.new(0,Span.new(0,0,0)); }
    visited.push(copy_name(owner));
    if depth < 32 {
        var i: usize = 0;
        while i < items.len() {
            if items[i].name.equals(owner) {
                var j: usize = 0;
                while j < items[i].nodes.len() {
                    let k = items[i].nodes[j].kind;
                    if (k == 26 || k == 54) && items[i].nodes[j].names.len() > 0 && items[i].nodes[j].names[0].equals(name) {
                        return copy_node(items[i].nodes[j]);
                    }
                    j += 1;
                }
                j = 0;
                while j < items[i].nodes.len() {
                    if items[i].nodes[j].kind == 1 && items[i].nodes[j].names.len() == 1 {
                        let found = search(items,items[i].nodes[j].names[0],name,visited,depth+1);
                        if found.kind != 0 { return found; }
                    }
                    j += 1;
                }
            }
            i += 1;
        }
    }
    return SyntaxNode.new(0,Span.new(0,0,0));
}

fn receiver(items: Array<ModuleDecl>, locals: Array<Local>, node: SyntaxNode): String {
    if node.kind == 11 {
        let i = find(locals,node.names[0]);
        if i < locals.len() && locals[i].ty.kind == 1 && locals[i].ty.names.len() == 1 { return copy_name(locals[i].ty.names[0]); }
    } else if node.kind == 15 { return receiver(items,locals,node.children[0]); }
    else if node.kind == 18 {
        let field = member(items,receiver(items,locals,node.children[0]),node.names[0]);
        if field.kind == 54 && field.children[0].kind == 1 && field.children[0].names.len() == 1 { return copy_name(field.children[0].names[0]); }
    }
    return String.new("");
}

pub fn signature(items: Array<ModuleDecl>, locals: Array<Local>, callee: SyntaxNode): SyntaxNode {
    if callee.kind == 11 {
        var i: usize = 0;
        while i < items.len() {
            if items[i].node_tag == 12 && items[i].name.equals(callee.names[0]) { return copy_node(items[i].nodes[0]); }
            i += 1;
        }
    } else if callee.kind == 18 {
        let owner = receiver(items,locals,callee.children[0]);
        if owner.len() > 0 { return member(items,owner,callee.names[0]); }
    }
    return SyntaxNode.new(0,site(callee.span));
}

// Walk only free occurrences. A later binding in a block does not hide an
// earlier use. Pattern bindings are local to the corresponding match arm.
pub class Captures {
    pub names: Array<String>;
    pub locations: Array<Span>;
    pub writes: Array<String>;
    pub order: Array<usize>;
    bound: Array<String>;
    new() {
        let names: Array<String> = [];
        let locations: Array<Span> = [];
        let writes: Array<String> = [];
        let bound: Array<String> = [];
        let order: Array<usize> = [];
        self.names = names;
        self.locations = locations;
        self.writes = writes;
        self.order = order;
        self.bound = bound;
    }

    fn mark(var self, expr: SyntaxNode) {
        let name = root(expr);
        if name.len() > 0 && !contains(self.bound,name) { self.writes.push(name); }
    }

    fn effects(var self, items: Array<ModuleDecl>, locals: Array<Local>, expr: SyntaxNode, callee: SyntaxNode, offset: usize, end: usize) {
        let function = signature(items,locals,callee);
        if function.kind != 26 { return; }
        var i: usize = 0;
        var index = offset;
        while i < function.children.len() {
            if function.children[i].kind == 27 {
                let change = (function.children[i].flags & 1) != 0;
                if (function.children[i].flags & 2) != 0 && callee.kind == 18 {
                    if change { self.mark(callee.children[0]); }
                } else {
                    if index < end && change { self.mark(expr.children[index]); }
                    index += 1;
                }
            }
            i += 1;
        }
    }

    fn collect(var self, expr: SyntaxNode, items: Array<ModuleDecl>, locals: Array<Local>) {
        let kind = expr.kind;
        let n = expr.children.len();
        if kind == 53 || kind == 1 || kind == 2 || kind == 3 || kind == 9 || kind == 58 { return; }
        if kind == 11 && !contains(self.bound,expr.names[0]) && !contains(self.names,expr.names[0]) && find(locals,expr.names[0]) < locals.len() {
            self.names.push(copy_name(expr.names[0]));
            self.locations.push(site(expr.span));
        }
        let base = self.bound.len();
        if kind == 14 { self.mark(expr.children[0]); }
        if kind == 19 { self.effects(items,locals,expr,expr.children[0],1,n); }
        if kind == 50 {
            let last = expr.children[n-1].children.len()-1;
            self.effects(items,locals,expr,expr.children[n-1].children[last],0,n-1);
        }
        if kind == 32 {
            self.collect(expr.children[n-1],items,locals);
            bound_names(expr.children[0],self.bound);
            return;
        }
        if kind == 45 { bound_names(expr.children[0],self.bound); }
        var i: usize = if kind == 49 { n-1 } else { 0 };
        while i < n {
            self.collect(expr.children[i],items,locals);
            i += 1;
        }
        if kind == 30 || kind == 45 { while self.bound.len() > base { self.bound.pop(); } }
    }

    pub fn analyze(var self, closure: SyntaxNode, items: Array<ModuleDecl>, locals: Array<Local>) {
        var i: usize = 0;
        while i < closure.children.len() {
            if closure.children[i].kind == 27 { bound_names(closure.children[i].children[0],self.bound); }
            if closure.children[i].kind == 30 { self.collect(closure.children[i],items,locals); }
            i += 1;
        }
        i = 0;
        while i < self.names.len() {
            self.order.push(i);
            var j = i;
            while j > 0 && before(self.names[i],self.names[self.order[j-1]]) {
                let prior = self.order[j-1];
                self.order.set(j,prior);
                j -= 1;
            }
            self.order.set(j,i);
            i += 1;
        }
    }

    pub fn mutated(self): bool {
        var i: usize = 0;
        while i < self.names.len() {
            if contains(self.writes,self.names[i]) { return true; }
            i += 1;
        }
        return false;
    }

    pub fn substitute(var self, expr: SyntaxNode, scoped: bool): SyntaxNode {
        let kind = expr.kind;
        if kind == 11 && !contains(self.bound,expr.names[0]) {
            var i: usize = 0;
            while i < self.order.len() {
                if self.names[self.order[i]].equals(expr.names[0]) {
                    if scoped {
                        var deref = named(12,String.new("$capture_view"),expr.span);
                        deref.children.push(copy_node(expr));
                        return deref;
                    }
                    var tuple = named(18,String.new("$captures"),expr.span.synthetic(3));
                    tuple.children.push(named(11,String.new("this"),expr.span.synthetic(2)));
                    var index = String.new("");
                    append_number(index,i);
                    var field = named(18,index,expr.span);
                    field.children.push(tuple);
                    return field;
                }
                i += 1;
            }
        }
        let base = self.bound.len();
        if kind == 45 { bound_names(expr.children[0],self.bound); }
        var target = header(expr);
        var i: usize = 0;
        while i < expr.children.len() {
            target.children.push(self.substitute(expr.children[i],scoped));
            i += 1;
        }
        if kind == 32 { bound_names(expr.children[0],self.bound); }
        if kind == 30 || kind == 45 { while self.bound.len() > base { self.bound.pop(); } }
        return target;
    }
}
