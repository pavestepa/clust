// Plan growable literals after path resolution. Aliases share a type decision,
// never ownership. Apply plans only after later uses in the block are known.
use core.string.String;
use crate.types.SyntaxNode;
use crate.source.Span;
use crate.expressions.{copy_name, copy_node};
use crate.diagnostic.append_number;
use crate.loader.site;

pub class Parameter {
    pub name: String;
    pub index: usize;
    pub ty: SyntaxNode;
    new(name: String, index: usize, ty: SyntaxNode) {
        self.name = name;
        self.index = index;
        self.ty = ty;
    }
}

fn vector(ty: SyntaxNode): bool {
    if ty.kind != 1 || ty.names.len() != 1 || !ty.names[0].equals(String.new("$core_vec")) || ty.children.len() != 1 { return false; }
    let kind = ty.children[0].kind;
    return kind == 1 || kind == 2 || kind == 3 || kind == 9 || kind == 58;
}

fn unsigned_long(n: String): bool {
    let count = n.len();
    return count >= 3 && n.at(count-3) == 117 && n.at(count-2) == 54 && n.at(count-1) == 52;
}

fn element(expr: SyntaxNode): SyntaxNode {
    if expr.kind == 56 || expr.kind == 59 { return copy_node(expr.children[0]); }
    if expr.kind == 25 { return copy_node(expr.children[1]); }
    if expr.kind == 15 || (expr.kind == 12 && expr.names[0].equals(String.new("-"))) { return element(expr.children[0]); }
    var result = SyntaxNode.new(1,site(expr.span));
    if expr.kind == 10 {
        if unsigned_long(expr.names[0]) { result.names.push(String.new("u64")); }
        else { result.names.push(String.new("i32")); }
    } else if expr.kind == 20 { result.names.push(String.new("f64")); }
    else if expr.kind == 21 { result.names.push(String.new("string")); }
    else if expr.kind == 22 { result.names.push(String.new("char")); }
    else if expr.kind == 23 { result.names.push(String.new("bool")); }
    else { result.kind = 0; }
    return result;
}

fn inferred(span: Span, ty: SyntaxNode): SyntaxNode {
    var result = SyntaxNode.new(1,site(span));
    result.names.push(String.new("$core_vec"));
    if ty.kind > 0 { result.children.push(copy_node(ty)); }
    return result;
}

fn method(name: String): bool {
    return name.equals(String.new("push")) || name.equals(String.new("pop")) ||
        name.equals(String.new("reserve")) || name.equals(String.new("capacity")) ||
        name.equals(String.new("clear")) || name.equals(String.new("drop_last")) || name.equals(String.new("at")) ||
        name.equals(String.new("is_empty")) || name.equals(String.new("insert")) || name.equals(String.new("remove")) ||
        name.equals(String.new("swap")) || name.equals(String.new("reverse")) || name.equals(String.new("extend")) ||
        name.equals(String.new("contains")) || name.equals(String.new("retain")) ||
        name.equals(String.new("set")) || name.equals(String.new("len"));
}

class Plan {
    names: Array<String>;
    roots: Array<usize>;
    sites: Array<Span>;
    types: Array<SyntaxNode>;
    active: Array<bool>;
    new() {
        let names: Array<String> = [];
        let roots: Array<usize> = [];
        let sites: Array<Span> = [];
        let types: Array<SyntaxNode> = [];
        let active: Array<bool> = [];
        self.names = names;
        self.roots = roots;
        self.sites = sites;
        self.types = types;
        self.active = active;
    }

    fn root(self, expr: SyntaxNode): usize {
        if expr.kind == 11 {
            var i = self.names.len();
            while i > 0 {
                i -= 1;
                if self.names[i].equals(expr.names[0]) { return self.roots[i]; }
            }
        }
        if expr.kind == 15 { return self.root(expr.children[0]); }
        if expr.kind == 19 && expr.children.len() == 1 && expr.children[0].kind == 18 &&
           (expr.children[0].names[0].equals(String.new("copy")) || expr.children[0].names[0].equals(String.new("clone"))) { return self.root(expr.children[0].children[0]); }
        return 0;
    }

    fn expect(var self, expr: SyntaxNode, ty: SyntaxNode) {
        if !vector(ty) { return; }
        if expr.kind == 17 {
            self.sites.push(site(expr.span));
            self.types.push(copy_node(ty));
            self.active.push(true);
        } else {
            let root = self.root(expr);
            if root != 0 {
                let t = inferred(self.sites[root-1], ty.children[0]);
                self.types.set(root-1,t);
                self.active.set(root-1,true);
            }
        }
    }

    fn bind(var self, pattern: SyntaxNode, root: usize) {
        if pattern.kind == 28 {
            self.names.push(copy_name(pattern.names[0]));
            self.roots.push(root);
        }
        var i: usize = 0;
        while i < pattern.children.len() { self.bind(pattern.children[i],0); i += 1; }
    }

    fn binding(var self, stmt: SyntaxNode) {
        let end = stmt.children.len()-1;
        var root = self.root(stmt.children[end]);
        if stmt.children[end].kind == 17 {
            if end == 2 { self.expect(stmt.children[end],stmt.children[1]); }
            else if stmt.children[0].kind == 28 {
                let ty = if stmt.children[end].children.len() > 0 { element(stmt.children[end].children[0]) }
                    else { SyntaxNode.new(0,site(stmt.span)) };
                self.types.push(inferred(stmt.children[end].span,ty));
                self.active.push(false);
                self.sites.push(site(stmt.children[end].span));
                root = self.sites.len();
            }
        }
        self.bind(stmt.children[0],root);
    }

    fn call(var self, expr: SyntaxNode, params: Array<Parameter>) {
        if expr.children[0].kind == 18 && method(expr.children[0].names[0]) {
            let root = self.root(expr.children[0].children[0]);
            if root > 0 {
                self.active.set(root-1,true);
                if self.types[root-1].children.len() == 0 && expr.children.len() > 1 &&
                   (expr.children[0].names[0].equals(String.new("push")) || expr.children[0].names[0].equals(String.new("insert"))) {
                    let ty = inferred(self.sites[root-1],element(expr.children[expr.children.len()-1]));
                    self.types.set(root-1,ty);
                }
            }
        }
        if expr.children[0].kind == 11 {
            var i: usize = 0;
            while i < params.len() {
                let index = params[i].index+1;
                if index < expr.children.len() && params[i].name.equals(expr.children[0].names[0]) {
                    self.expect(expr.children[index],params[i].ty);
                }
                i += 1;
            }
        }
    }

    pub fn visit(var self, expr: SyntaxNode, result: SyntaxNode, params: Array<Parameter>) {
        let base = self.names.len();
        let kind = expr.kind;
        let function = kind == 26 || kind == 53;
        var i: usize = 0;
        while i < expr.children.len() {
            if function && expr.children[i].kind == 30 && i > 0 {
                self.visit(expr.children[i],expr.children[i-1],params);
            } else { self.visit(expr.children[i],result,params); }
            if kind == 45 && i == 0 { self.bind(expr.children[i],0); }
            i += 1;
        }
        if kind == 27 { self.bind(expr.children[0],0); }
        if kind == 32 { self.binding(expr); }
        if kind == 33 && expr.children.len() > 0 { self.expect(expr.children[0],result); }
        if kind == 19 { self.call(expr,params); }
        if kind == 30 || kind == 45 || function || kind == 52 {
            while self.names.len() > base { self.names.pop(); self.roots.pop(); }
        }
    }

    pub fn transform(self, expr: SyntaxNode): SyntaxNode {
        if expr.kind == 17 {
            var i: usize = 0;
            while i < self.sites.len() {
                if self.active[i] && self.sites[i].source == expr.span.source && self.sites[i].start == expr.span.start &&
                   self.sites[i].end == expr.span.end && vector(self.types[i]) { return self.literal(expr,self.types[i]); }
                i += 1;
            }
        }
        var result = SyntaxNode.new(expr.kind, site(expr.span));
        result.flags = expr.flags;
        var i: usize = 0;
        while i < expr.names.len() { result.names.push(copy_name(expr.names[i])); i += 1; }
        i = 0;
        while i < expr.children.len() { result.children.push(self.transform(expr.children[i])); i += 1; }
        return result;
    }

    fn literal(self, expr: SyntaxNode, ty: SyntaxNode): SyntaxNode {
        var name = String.new("$array_");
        append_number(name,expr.span.source);
        name.append("_");
        append_number(name,expr.span.start);
        var block = SyntaxNode.new(30,site(expr.span));
        var binding = SyntaxNode.new(32,expr.span.synthetic(1));
        binding.flags = 1;
        var pattern = SyntaxNode.new(28,expr.span.synthetic(2));
        pattern.flags = 1;
        pattern.names.push(copy_name(name));
        binding.children.push(pattern);
        var value = SyntaxNode.new(56,expr.span.synthetic(3));
        value.children.push(copy_node(ty));
        binding.children.push(value);
        block.children.push(binding);
        var i: usize = 0;
        while i < expr.children.len() {
            var receiver = SyntaxNode.new(11,expr.children[i].span.synthetic(8));
            receiver.names.push(copy_name(name));
            var member = SyntaxNode.new(18,expr.children[i].span.synthetic(9));
            member.names.push(String.new("push"));
            member.children.push(receiver);
            var call = SyntaxNode.new(19,expr.children[i].span.synthetic(10));
            call.children.push(member);
            if expr.children[i].kind == 17 && vector(ty.children[0]) { call.children.push(self.literal(expr.children[i],ty.children[0])); }
            else { call.children.push(self.transform(expr.children[i])); }
            var statement = SyntaxNode.new(31,expr.children[i].span.synthetic(11));
            statement.children.push(call);
            block.children.push(statement);
            i += 1;
        }
        var local = SyntaxNode.new(11,expr.span.synthetic(4));
        local.names.push(name);
        var last = SyntaxNode.new(31,expr.span.synthetic(5));
        last.children.push(local);
        block.children.push(last);
        var branch = SyntaxNode.new(39,site(expr.span));
        branch.children.push(block);
        return branch;
    }
}

pub fn lower_arrays(source: SyntaxNode, params: Array<Parameter>): SyntaxNode {
    var plan = Plan.new();
    plan.visit(source, SyntaxNode.new(0,site(source.span)), params);
    return plan.transform(source);
}
