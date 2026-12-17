// Fixed-point result identities for interface forwarding functions.
// Zero denotes an unknown identity. Other entries are one-based parameters.
use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.expressions.copy_name;
use crate.loader.contains;
use crate.signatures.generic_count;

fn simple(node: SyntaxNode): bool {
    let k = node.kind;
    if k == 10 || k == 11 || (k >= 20 && k <= 23) { return true; }
    if k == 12 || k == 15 { return simple(node.children[0]); }
    return k == 13 && simple(node.children[0]) && simple(node.children[1]);
}

pub class Origins {
    pub names: Array<String>;
    pub ids: Array<usize>;
    new() {
        let names: Array<String> = [];
        let ids: Array<usize> = [];
        self.names = names;
        self.ids = ids;
    }

    pub fn bind(var self, name: String, id: usize) {
        self.names.push(copy_name(name));
        self.ids.push(id);
    }

    pub fn find(self, name: String): usize {
        var i = self.names.len();
        while i > 0 {
            i -= 1;
            if self.names[i].equals(name) { return self.ids[i]; }
        }
        return 0;
    }

    fn restore(var self, n: usize) {
        while self.names.len() > n { self.names.pop(); self.ids.pop(); }
    }

    fn call(var self, node: SyntaxNode, callee: SyntaxNode, start: usize, end: usize, known: Origins): usize {
        if callee.kind != 11 || contains(self.names,callee.names[0]) { return 0; }
        let source = known.find(callee.names[0]);
        if source == 0 || source > end-start { return 0; }
        var i = start;
        while i < end {
            if i != start+source-1 && !simple(node.children[i]) { return 0; }
            i += 1;
        }
        return self.expr(node.children[start+source-1],known);
    }

    fn expr(var self, node: SyntaxNode, known: Origins): usize {
        let k = node.kind;
        if k == 11 { return self.find(node.names[0]); }
        if k == 15 { return self.expr(node.children[0],known); }
        if k == 39 { return self.block(node.children[0],known); }
        if k == 37 && node.children.len()==3 && simple(node.children[0]) {
            let yes = self.block(node.children[1],known);
            if yes != 0 && self.expr(node.children[2],known) == yes { return yes; }
        }
        if k == 19 { return self.call(node,node.children[0],1,node.children.len(),known); }
        if k == 50 {
            let last = node.children.len()-1;
            let callee = node.children[last].children.len()-1;
            return self.call(node,node.children[last].children[callee],0,last,known);
        }
        return 0;
    }

    fn block(var self, node: SyntaxNode, known: Origins): usize {
        if node.children.len() == 0 { return 0; }
        let base = self.names.len();
        let last = node.children.len()-1;
        var i: usize = 0;
        while i < last {
            if node.children[i].kind != 32 || node.children[i].flags != 0 || node.children[i].children.len() != 2 ||
                node.children[i].children[0].kind != 28 { self.restore(base); return 0; }
            let value = self.expr(node.children[i].children[1],known);
            if value == 0 { self.restore(base); return 0; }
            self.bind(node.children[i].children[0].names[0],value);
            i += 1;
        }
        let k = node.children[last].kind;
        var result: usize = 0;
        if (k == 33 || k == 31) && node.children[last].children.len() == 1 {
            result = self.expr(node.children[last].children[0],known);
        }
        self.restore(base);
        return result;
    }

    pub fn infer(var self, name: String, function: SyntaxNode, interfaces: Array<String>) {
        if self.find(name) != 0 { return; }
        let last = function.children.len()-1;
        if function.children[last].kind != 30 || last == 0 { return; }
        let result = last-1;
        if function.children[result].kind != 1 || function.children[result].children.len() != 0 ||
            function.children[result].names.len()!=1 || !contains(interfaces,function.children[result].names[0]) { return; }
        let count = generic_count(function.children);
        var i: usize = 0;
        while i < count {
            if function.children[i].names[0].equals(function.children[result].names[0]) { return; }
            i += 1;
        }
        var locals = Origins.new();
        var candidate: usize = 0;
        var matches: usize = 0;
        while i < result {
            if function.children[i].children[0].kind == 28 {
                var index: usize = 0;
                if function.children[i].children.len() == 2 && crate.environment.same_type(function.children[result],function.children[i].children[1]) {
                    index = i-count+1;
                    candidate = index;
                    matches += 1;
                }
                locals.bind(function.children[i].children[0].names[0],index);
            }
            i += 1;
        }
        let previous = self.names.len();
        if matches == 1 { self.bind(name,candidate); }
        let value = locals.block(function.children[last],self);
        self.restore(previous);
        if value > 0 { self.bind(name,value); }
    }
}

pub fn summaries(items: Array<ModuleDecl>, interfaces: Array<String>): Origins {
    var known = Origins.new();
    if interfaces.len() == 0 { return known; }
    while true {
        let n = known.names.len();
        var i: usize = 0;
        while i < items.len() {
            if items[i].node_tag == 12 { known.infer(items[i].name,items[i].nodes[0],interfaces); }
            i += 1;
        }
        if n == known.names.len() { break; }
    }
    return known;
}
