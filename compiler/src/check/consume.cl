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

// A store is a postcondition on normal return. A zero input denotes
// unknown behavior. Parameter positions are one-based as in HIR locals.
pub class Store {
    pub receiver: usize;
    pub field: usize;
    pub input: usize;
    // A nonzero guard selects input or other. A zero other leaves
    // the field intact. Only effect-free forwarding can be expanded.
    pub guard: usize;
    pub other: usize;
    pub transparent: bool;
    // Scalar effects refer only to formal positions. Sections 0 and 5
    // surround the branch, 1/2 and 3/4 surround each possible store.
    pub effects: Array<Node>;
    new(receiver: usize, field: usize, input: usize) {
        self.receiver = receiver;
        self.field = field;
        self.input = input;
        self.guard = 0;
        self.other = 0;
        self.transparent = true;
        let effects: Array<Node> = [];
        self.effects = effects;
    }
}

// A reverse call edge maps argument positions back to direct parameters.
// Missing positions stop the proof at computed arguments and projections.
class StoreEdge {
    pub caller: usize;
    pub next: usize;
    pub positions: Array<usize>;
    pub transparent: bool;
    new(caller: usize, next: usize, positions: Array<usize>, transparent: bool) {
        self.transparent = transparent;
        self.caller = caller;
        self.next = next;
        self.positions = positions;
    }
}

fn position(function: Node, value: Node): usize {
    if value.kind==18 || value.kind==30 { return position(function,value.children[0]); }
    if value.kind!=11 && value.kind!=12 { return 0; }
    let local = function.children[value.slot];
    return if local.slot!=0 {local.slot} else {local.parameter};
}

pub fn effect_scalar(ty: String): bool {
    return crate.hir.integer(ty)<12 || ty.equals(String.new("bool"));
}

// A copied scalar tree cannot move an object, call an unknown function,
// introduce local storage or change which successor runs.
fn normalize_effect(var expr: Node, function: Node, store: Store, first: usize): bool {
    let k = expr.kind;
    if k==11 || k==12 {
        let i = position(function,expr);
        if i==0 || i==store.guard || !effect_scalar(expr.ty) { return false; }
        expr.slot = i;
        return true;
    }
    if k==25 {
        if !effect_scalar(expr.ty) || position(function,expr.children[0])!=store.receiver { return false; }
        expr.children[0].slot = store.receiver;
        return true;
    }
    // Only original direct entries have stable IDs across inference passes.
    if k==15 {
        if expr.slot>=first || (!expr.ty.equals(String.new("()")) && !effect_scalar(expr.ty)) { return false; }
    } else if k!=10 && k!=13 && k!=14 && k!=18 && k!=21 && k!=22 { return false; }
    var i: usize = 0;
    while i<expr.children.len() {
        if !normalize_effect(expr.children[i],function,store,first) { return false; }
        i += 1;
    }
    return true;
}

fn capture(var store: Store, function: Node, first: usize, block: Node, start: usize, end: usize, section: usize): bool {
    var i = start;
    while i<end {
        let stmt = block.children[i];
        if stmt.kind==6 {
            var item = crate.hir.copy_place(stmt);
            item.slot = section;
            if !normalize_effect(item.children[0],function,store,first) { return false; }
            store.effects.push(item);
        } else if stmt.kind!=4 { return false; }
        i += 1;
    }
    return true;
}

fn remap_effect(var item: Node, positions: Array<usize>) {
    if item.kind==11 || item.kind==12 { item.slot = positions[item.slot-1]; }
    var i: usize = 0;
    while i<item.children.len() {
        remap_effect(item.children[i],positions);
        i += 1;
    }
}

pub class Facts {
    pub stores: Array<Store>;
    store_heads: Array<usize>;
    store_edges: Array<StoreEdge>;
    new_store: bool;
    offsets: Array<usize>;
    // 0 borrows, 1 stores into fields, 2 requires an unconditional owner.
    // The strongest use wins across all forwarding paths.
    consumed: Array<u8>;
    heads: Array<usize>;
    callers: Array<usize>;
    links: Array<usize>;
    pending: Array<usize>;
    new() {
        let stores: Array<Store> = [];
        self.stores = stores;
        let store_heads: Array<usize> = [];
        let store_edges: Array<StoreEdge> = [];
        self.store_heads = store_heads;
        self.store_edges = store_edges;
        self.new_store = false;
        let offsets: Array<usize> = [];
        let consumed: Array<u8> = [];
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
            self.stores.push(Store.new(0,0,0));
            self.store_heads.push(0);
            if items[i].node_tag==12 {
                var j = generic_count(items[i].nodes[0].children);
                while j < items[i].nodes[0].children.len() && items[i].nodes[0].children[j].kind==27 {
                    self.consumed.push(0);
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
            if self.consumed[self.offsets[entry.declaration]+i]!=0 { entry.modes[i] = 0; }
            i += 1;
        }
    }

    pub fn field_input(self, entry: Entry, index: usize): bool {
        return self.consumed[self.offsets[entry.declaration]+index]==1;
    }

    fn forward(var self, target: usize, caller: usize) {
        self.links.push(self.heads[target]);
        self.callers.push(caller);
        self.heads[target] = self.callers.len();
    }

    fn mark(var self, id: usize, demand: u8) {
        if self.consumed[id]<demand {
            self.consumed[id] = demand;
            self.pending.push(id);
        }
    }

    fn visit(var self, value: Node, function: Node, entry: Entry, declaration: SyntaxNode, var taken: Array<u8>) {
        var i: usize = 0;
        while i < value.children.len() {
            let call = value.kind==15 || value.kind==27;
            let unary = value.kind==13 && (value.name.equals(String.new("task_join")) ||
                value.name.equals(String.new("task_cancel")) || value.name.equals(String.new("storage_detach")));
            // The synthetic spawn tuple can carry a scoped class argument.
            // Its address is used only until the verified wait.
            let tuple_owner = value.kind==23 && value.children[i].kind!=18;
            let stored = unary || value.kind==28 || tuple_owner || value.kind==24 ||
                (value.kind==21 && i==1 && value.name.equals(String.new("=")));
            if call || stored {
                var position = parameter(function,value.children[i]);
                // Forwarding a matched payload into another variant needs
                // the original owner. Otherwise the arm would return a view
                // in an enum whose other arms use the owning result layout.
                if position==0 && value.kind==28 && value.children[i].kind==30 {
                    let payload = value.children[i].children[0];
                    if payload.kind==12 { position = function.children[payload.slot].declaration; }
                }
                if position>0 && position<=function.slot {
                    let p = position-1;
                    if !entry.types[p].copyable && (declaration.children[p].flags & 2)==0 {
                        if stored {
                            let field = value.kind==21 && value.children[0].kind==25;
                            let demand: u8 = if field {1} else {2};
                            if taken[p]<demand { taken[p] = demand; }
                        }
                        else {
                            // New omits the receiver, but flags and forwarding
                            // edges are indexed by the complete signature.
                            let offset: usize = if value.kind==27 {1} else {0};
                            let target = self.offsets[value.declaration]+i+offset;
                            if self.consumed[target]>taken[p] { taken[p] = self.consumed[target]; }
                            if entry.modes[p]==1 && taken[p]<2 {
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

    fn leaf(self, function: Node, expr: Node): Store {
        if expr.kind==21 && expr.name.equals(String.new("=")) && expr.children[0].kind==25 {
            return Store.new(position(function,expr.children[0].children[0]),expr.children[0].slot,position(function,expr.children[1]));
        }
        if expr.kind==15 && expr.declaration<self.stores.len() {
            let effect = self.stores[expr.declaration];
            if effect.input!=0 && effect.guard==0 && effect.input<=expr.children.len() && effect.receiver<=expr.children.len() {
                let receiver = position(function,expr.children[effect.receiver-1]);
                let input = position(function,expr.children[effect.input-1]);
                var result = Store.new(receiver,effect.field,input);
                result.transparent = effect.transparent && expr.children.len()==2;
                return result;
            }
        }
        return Store.new(0,0,0);
    }

    fn store_index(self, function: Node, block: Node, entry: Entry): usize {
        var i: usize = 0;
        while i<block.children.len() {
            if block.children[i].kind==6 {
                let effect = self.leaf(function,block.children[i].children[0]);
                if effect.receiver!=0 && effect.input!=0 && !entry.types[effect.input-1].copyable { return i; }
            }
            i += 1;
        }
        return i;
    }

    fn conditional(self, function: Node, entry: Entry, first: usize, block: Node, start: usize, split: usize): Store {
        let expr = block.children[split].children[0];
        let guard = position(function,expr.children[0]);
        if guard==0 || entry.modes[guard-1]!=0 || !entry.types[guard-1].name.equals(String.new("bool")) {
            return Store.new(0,0,0);
        }
        let taken = expr.children[1];
        let at = self.store_index(function,taken,entry);
        if at==taken.children.len() { return Store.new(0,0,0); }
        var yes = self.leaf(function,taken.children[at].children[0]);
        if yes.input==yes.receiver || entry.modes[yes.receiver-1]!=2 { return Store.new(0,0,0); }
        yes.guard = guard;
        if !capture(yes,function,first,block,start,split,0) || !capture(yes,function,first,taken,0,at,1) ||
           !capture(yes,function,first,taken,at+1,taken.children.len(),2) { return Store.new(0,0,0); }
        if expr.children.len()==3 {
            let other = expr.children[2];
            let skip = self.store_index(function,other,entry);
            if skip<other.children.len() {
                let no = self.leaf(function,other.children[skip].children[0]);
                if no.receiver!=yes.receiver || no.field!=yes.field || no.input==yes.receiver { return Store.new(0,0,0); }
                if no.input==yes.input && yes.effects.len()==0 && other.children.len()==1 && split+1==block.children.len() {
                    yes.guard = 0;
                    yes.transparent = false;
                    return yes;
                }
                if !no.transparent || no.input==yes.input { return Store.new(0,0,0); }
                yes.other = no.input;
            }
            if !capture(yes,function,first,other,0,skip,3) ||
               !capture(yes,function,first,other,skip+1,other.children.len(),4) { return Store.new(0,0,0); }
        }
        if !yes.transparent || !capture(yes,function,first,block,split+1,block.children.len(),5) { return Store.new(0,0,0); }
        var i: usize = 0;
        while i<function.slot {
            if i+1!=yes.receiver && i+1!=guard && i+1!=yes.input && i+1!=yes.other &&
               (entry.modes[i]!=2 || !effect_scalar(entry.types[i].name)) { return Store.new(0,0,0); }
            i += 1;
        }
        return yes;
    }

    fn store(var self, function: Node, entry: Entry, declaration: SyntaxNode, first: usize) {
        if self.stores[entry.declaration].input!=0 || (declaration.flags & 32)!=0 ||
           !function.ty.equals(String.new("()")) ||
           crate.construction_state.method(function.name,String.new("$init")) { return; }
        let source = declaration.children[function.slot+1];
        if source.children.len()==0 { return; }
        let block = function.children[function.children.len()-1];
        if block.children.len()<source.children.len() { return; }
        if function.slot>=3 && (declaration.flags & 1)==0 {
            let start = block.children.len()-source.children.len();
            var split = start;
            while split<block.children.len() {
                let statement = block.children[split];
                if statement.kind==6 && statement.children[0].kind==19 {
                    let effect = self.conditional(function,entry,first,block,start,split);
                    if effect.input!=0 {
                        self.stores[entry.declaration] = effect;
                        self.new_store = true;
                    }
                    return;
                }
                split += 1;
            }
        }
        // Only a direct zero-argument call may precede the terminal store.
        // On failure or cancellation its successor is never reached.
        var prior: usize = 0;
        while prior+1<source.children.len() {
            let stmt = source.children[prior];
            if stmt.kind!=31 || stmt.children[0].kind!=19 || stmt.children[0].children.len()!=1 ||
               stmt.children[0].children[0].kind!=11 { return; }
            prior += 1;
        }
        let transparent = prior==0 && (declaration.flags & 1)==0;

        let last = block.children[block.children.len()-1];
        if last.kind!=6 { return; }
        let expr = last.children[0];
        var receiver: usize = 0;
        var field: usize = 0;
        var input: usize = 0;
        if expr.kind==21 && expr.name.equals(String.new("=")) && expr.children[0].kind==25 {
            receiver = position(function,expr.children[0].children[0]);
            field = expr.children[0].slot;
            input = position(function,expr.children[1]);
        } else if expr.kind==15 && expr.declaration<self.stores.len() && expr.children.len()>=2 {
            var plain = transparent && expr.children.len()==function.slot;
            var positions: Array<usize> = [];
            var i: usize = 0;
            var writable = false;
            var owner = false;
            while i<expr.children.len() {
                let index = position(function,expr.children[i]);
                var earlier: usize = 0;
                while plain && earlier<i {
                    if positions[earlier]==index { plain = false; }
                    earlier += 1;
                }
                if index!=0 && entry.modes[index-1]==2 && expr.children[i].kind==18 && expr.children[i].flags==2 {
                    positions.push(index);
                    writable = true;
                } else if index!=0 && !entry.types[index-1].copyable && entry.modes[index-1]!=2 {
                    positions.push(index);
                    owner = true;
                } else if index!=0 && entry.modes[index-1]==0 && entry.types[index-1].name.equals(String.new("bool")) {
                    positions.push(index);
                } else {
                    plain = false;
                    positions.push(0);
                }
                i += 1;
            }
            if writable && owner {
                let target = expr.declaration;
                self.store_edges.push(StoreEdge.new(entry.declaration,self.store_heads[target],positions,plain));
                self.store_heads[target] = self.store_edges.len();
            }
            return;
        }
        if receiver!=0 && input!=0 && input!=receiver && entry.modes[receiver-1]==2 && !entry.types[input-1].copyable {
            var effect = Store.new(receiver,field,input);
            effect.transparent = transparent;
            self.stores[entry.declaration] = effect;
            self.new_store = true;
        }
    }

    // Only a proven store can seed a chain. A cycle of forwarding calls
    // without an assignment proves nothing. Each caller is installed once.
    fn propagate_stores(var self): bool {
        var changed = self.new_store;
        self.new_store = false;
        if self.store_edges.len()==0 { return changed; }
        // Previously known targets can gain callers as entries specialize.
        var installed: Array<usize> = [];
        var i: usize = 0;
        while i<self.store_heads.len() {
            if self.store_heads[i]!=0 && self.stores[i].input!=0 { installed.push(i); }
            i += 1;
        }
        while installed.len()>0 {
            match installed.pop() {
                Option.Some(target) => {
                    let receiver_index = self.stores[target].receiver+0;
                    let input_index = self.stores[target].input+0;
                    let field = self.stores[target].field+0;
                    let flag = self.stores[target].guard+0;
                    let alternative = self.stores[target].other+0;
                    let transparent = self.stores[target].transparent;
                    var link = self.store_heads[target];
                    while link!=0 {
                        let edge = self.store_edges[link-1];
                        let caller = edge.caller;
                        if self.stores[caller].input==0 && receiver_index<=edge.positions.len() && input_index<=edge.positions.len() {
                            let receiver = edge.positions[receiver_index-1];
                            let input = edge.positions[input_index-1];
                            if receiver!=0 && input!=0 && input!=receiver {
                                var effect = Store.new(receiver,field,input);
                                effect.transparent = transparent && edge.transparent;
                                if flag!=0 && effect.transparent && flag<=edge.positions.len() && alternative<=edge.positions.len() {
                                    effect.guard = edge.positions[flag-1];
                                    if alternative!=0 { effect.other = edge.positions[alternative-1]; }
                                }
                                if flag==0 || (effect.guard!=0 && (alternative==0 ||
                                   (effect.other!=0 && effect.other!=receiver && effect.other!=input))) {
                                    var j: usize = 0;
                                    while j<self.stores[target].effects.len() {
                                        var item = crate.hir.copy_place(self.stores[target].effects[j]);
                                        remap_effect(item,edge.positions);
                                        effect.effects.push(item);
                                        j += 1;
                                    }
                                    self.stores[caller] = effect;
                                    installed.push(caller);
                                    changed = true;
                                }
                            }
                        }
                        link = edge.next;
                    }
                },
                Option.None => { assert(false); },
            };
        }
        i = 0;
        while i<self.store_heads.len() { self.store_heads[i] = 0; i += 1; }
        self.store_edges.clear();
        return changed;
    }

    pub fn record(var self, function: Node, entry: Entry, declaration: SyntaxNode, generic: bool, first: usize, var errors: Array<Diagnostic>) {
        var taken: Array<u8> = [];
        var i: usize = 0;
        while i < function.slot { taken.push(0); i += 1; }
        if function.slot==0 { return; }
        // A per-declaration postcondition must hold for every instantiation.
        if !generic { self.store(function,entry,declaration,first); }
        self.visit(function.children[function.children.len()-1],function,entry,declaration,taken);
        i = 0;
        while i < function.slot {
            if taken[i]!=0 {
                if entry.modes[i]==2 {
                    errors.push(Diagnostic.new("E0398",String.new("a `var` parameter is a mutable borrow and cannot be consumed"),site(declaration.children[i].span)));
                    return;
                }
                let id = self.offsets[entry.declaration]+i;
                self.mark(id,taken[i]);
            }
            i += 1;
        }
    }

    pub fn propagate(var self): bool {
        if !self.propagate_stores() && self.pending.len()==0 { return false; }
        var i: usize = 0;
        while i < self.heads.len() {
            if self.consumed[i]!=0 && self.heads[i]!=0 { self.pending.push(i); }
            i += 1;
        }
        while self.pending.len()>0 {
            match self.pending.pop() {
                Option.Some(target) => {
                    var link = self.heads[target];
                    while link!=0 {
                        let caller = self.callers[link-1];
                        let demand = self.consumed[target]+0;
                        self.mark(caller,demand);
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
