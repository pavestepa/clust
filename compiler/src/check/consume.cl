// Consumption is a property of the original declaration, including all
// instantiated entries. Reverse edges connect only direct parameter views.
// Projected fields and freshly bound aliases never promote the owner.
use core.option.Option;
use core.string.String;
use crate.modules.ModuleDecl;
use crate.types.SyntaxNode;
use crate.entries.Entry;
use crate.hir.Node;
use crate.signatures.generic_count;
use crate.diagnostic.Diagnostic;
use crate.loader.site;

fn parameter(function: Node, value: Node): usize {
    if value.kind==18 || value.kind==29 || value.kind==30 { return parameter(function,value.children[0]); }
    if value.kind!=12 { return 0; }
    let id = value.slot;
    if function.children[id].slot>0 { return function.children[id].slot; }
    return function.children[id].parameter;
}

pub class Facts {
    offsets: Array<usize>;
    consumed: Array<bool>;
    heads: Array<usize>;
    callers: Array<usize>;
    links: Array<usize>;
    pending: Array<usize>;
    new() {
        let offsets: Array<usize> = [];
        let consumed: Array<bool> = [];
        let heads: Array<usize> = [];
        let callers: Array<usize> = [];
        let links: Array<usize> = [];
        let pending: Array<usize> = [];
        self.offsets = offsets;
        self.consumed = consumed;
        self.heads = heads;
        self.callers = callers;
        self.links = links;
        self.pending = pending;
    }

    pub fn prepare(var self, items: Array<ModuleDecl>) {
        var i: usize = 0;
        while i < items.len() {
            self.offsets.push(self.consumed.len());
            if items[i].node_tag==12 {
                var j = generic_count(items[i].nodes[0].children);
                while j < items[i].nodes[0].children.len() && items[i].nodes[0].children[j].kind==27 {
                    self.consumed.push(false);
                    self.heads.push(0);
                    j += 1;
                }
            }
            i += 1;
        }
    }

    pub fn apply(self, var entry: Entry) {
        var i: usize = 0;
        while i+1 < entry.types.len() {
            if self.consumed[self.offsets[entry.declaration]+i] { entry.modes[i] = 0; }
            i += 1;
        }
    }

    fn forward(var self, target: usize, caller: usize) {
        self.links.push(self.heads[target]);
        self.callers.push(caller);
        self.heads[target] = self.callers.len();
    }

    fn mark(var self, id: usize) {
        if !self.consumed[id] {
            self.consumed[id] = true;
            self.pending.push(id);
        }
    }

    fn visit(var self, value: Node, function: Node, entry: Entry, declaration: SyntaxNode, var taken: Array<bool>) {
        var i: usize = 0;
        while i < value.children.len() {
            let call = value.kind==15 || value.kind==27;
            let unary = value.kind==13 && (value.name.equals(String.new("task_join")) ||
                value.name.equals(String.new("task_cancel")) || value.name.equals(String.new("storage_detach")));
            let stored = unary || value.kind==28 || value.kind==23 || value.kind==24 || (value.kind==21 && i==1 && value.name.equals(String.new("=")));
            if call || stored {
                let position = parameter(function,value.children[i]);
                if position>0 && position<=function.slot {
                    let p = position-1;
                    if !entry.types[p].copyable && (declaration.children[p].flags & 2)==0 {
                        if stored { taken[p] = true; }
                        else {
                            // New omits the receiver, but flags and forwarding
                            // edges are indexed by the complete signature.
                            let offset: usize = if value.kind==27 {1} else {0};
                            let target = self.offsets[value.declaration]+i+offset;
                            if self.consumed[target] { taken[p] = true; }
                            else if entry.modes[p]==1 {
                                let caller = self.offsets[entry.declaration]+p;
                                self.forward(target,caller);
                            }
                        }
                    }
                }
            }
            self.visit(value.children[i],function,entry,declaration,taken);
            i += 1;
        }
    }

    pub fn record(var self, function: Node, entry: Entry, declaration: SyntaxNode, var errors: Array<Diagnostic>) {
        var taken: Array<bool> = [];
        var i: usize = 0;
        while i < function.slot { taken.push(false); i += 1; }
        if function.slot==0 { return; }
        self.visit(function.children[function.children.len()-1],function,entry,declaration,taken);
        i = 0;
        while i < function.slot {
            if taken[i] {
                if entry.modes[i]==2 {
                    errors.push(Diagnostic.new("E0398",String.new("a `var` parameter is a mutable borrow and cannot be consumed"),site(declaration.children[i].span)));
                    return;
                }
                let id = self.offsets[entry.declaration]+i;
                self.mark(id);
            }
            i += 1;
        }
    }

    pub fn propagate(var self): bool {
        if self.pending.len()==0 { return false; }
        var i: usize = 0;
        while i < self.heads.len() {
            if self.consumed[i] && self.heads[i]!=0 { self.pending.push(i); }
            i += 1;
        }
        while self.pending.len()>0 {
            match self.pending.pop() {
                Option.Some(target) => {
                    var link = self.heads[target];
                    self.heads[target] = 0;
                    while link!=0 {
                        let caller = self.callers[link-1];
                        self.mark(caller);
                        link = self.links[link-1];
                    }
                },
                Option.None => { assert(false); },
            };
        }
        i = 0;
        while i < self.heads.len() { self.heads[i] = 0; i += 1; }
        while self.callers.len()>0 { self.callers.pop(); self.links.pop(); }
        return true;
    }
}
