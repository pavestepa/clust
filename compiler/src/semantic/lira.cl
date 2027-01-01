// LIRA (Logical Intermediate Representation and Analysis).
// Conditional nominations from structurally valid, pruned MIR. The low bits
// are independent alternatives, not permissions to remove an operation.
// 1 copied recurrence, 2 record count, 4 indexed table, 8 byte fold,
// 16 closed byte sum, 32 independent updates with a weighted observation,
// 64 forwarded predicate, 128 forwarded sum. All require final contracts.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.puro_graph.Graph;
use crate.puro_demand.Demand;
use crate.semantic.Region;

fn propose(f: Builder, functions: Array<Node>, region: Region): u8 {
    var fresh = false;
    var copy = false;
    var fill = false;
    var set = false;
    var length = false;
    var observes = false;
    var add = false;
    var i: usize = 0;
    while i<region.ops.len() {
        let op = region.ops[i];
        let b = f.blocks[i];
        if b.kind==7 && b.op==14 && f.locals[b.target.slot].ty.equals(String.new("$core_vec<u8>")) { fresh = true; }
        if op==16 { copy = true; }
        if op==12 { length = true; }
        if op==14 { set = true; }
        if op==2 && b.name.equals(String.new("+")) { add = true; }
        if op==9 && b.op==8 {
            if functions[b.slot].name.equals(String.new("$core_bytes_append_zeros")) { fill = true; }
            if f.locals[b.target.slot].ty.equals(String.new("bool")) { observes = true; }
        }
        i += 1;
    }
    var mask: u8 = 0;
    let cyclic = region.heads.len()!=0;
    if fresh && set && copy && cyclic && add && region.reads!=0 { mask = mask | 1; }
    if cyclic && length && observes && add { mask = mask | 2; }
    if fresh && fill && (set || region.reads!=0) { mask = mask | 4; }
    if cyclic && length && region.reads!=0 && add { mask = mask | 8; }
    return mask;
}

pub fn inspect(f: Builder, functions: Array<Node>, views: Array<bool>, demand: Demand): u8 {
    if f.blocks.len()==0 || f.blocks.len()>2048 || f.locals.len()>2048 { return 0; }
    let empty: Array<bool> = [];
    let region = Region.new(f,functions,empty,empty,demand,0);
    var mask = propose(f,functions,region);
    if (mask & 8)!=0 && crate.semantic.stage()>=9 {
        var proof = crate.semantic_values.Sum.new();
        crate.semantic_values.reduce(f,functions,views,proof);
        if proof.valid { mask = mask | 16; }
    }
    if (mask & 1)!=0 && crate.semantic.stage()>=10 {
        var recurrence = crate.semantic_fold.Recurrence.new();
        let pending: Array<u8> = [];
        if crate.semantic_fold.recognize(f,functions,views,pending,true,recurrence) { mask = mask | 32; }
    }
    return mask;
}

// The only information allowed to cross COLI is the set of candidate
// families per function. Physical operands must come from the final MIR.
pub class Model {
    pub models: Array<u8>;
    pub turns: Array<u8>;
    pub logical: Array<u8>;
    pub bounds: Array<u8>;

    new(functions: Array<Node>, graphs: Array<Builder>, edges: crate.calls.Edges, enabled: bool, var cache: crate.semantic_cache.Cache) {
        var logical: Array<u8> = [];
        var bounds: Array<u8> = [];
        if enabled {
            let empty: Array<bool> = [];
            let no_demand = Demand.new();
            let ranges = crate.semantic.stage()>=12;
            var i: usize = 0;
            while i<graphs.len() {
                var key: u64 = 0;
                var saved: usize = 65536;
                if cache.enabled {
                    key = cache.key(i,functions,graphs,edges);
                    saved = cache.lookup(key,functions[i].name);
                }
                if saved<65536 {
                    logical.push((saved & 255) as u8);
                    bounds.push((saved >> 8) as u8);
                } else {
                    let mask = inspect(graphs[i],functions,empty,no_demand);
                    logical.push(mask);
                    if ranges {
                        let range = crate.semantic_bounds.candidate(graphs[i],functions);
                        bounds.push(range);
                        if key!=0 { cache.remember(key,mask,range); }
                    }
                }
                i += 1;
            }
            if crate.semantic.stage()>=11 {
                let pending: Array<u8> = [];
                crate.semantic_helpers.compose(logical,graphs,empty,pending);
            }
        }
        var turns: Array<u8> = [];
        if enabled && crate.semantic.stage()>=20 {
            var j: usize = 0;
            while j<graphs.len() {
                turns.push(turn(graphs[j]));
                j += 1;
            }
        }
        // These nominations do not use the recurrence cache. Never retain
        // physical indices or loans across relowering.
        var models: Array<u8> = [];
        if enabled && crate.puro_models.stage()>=11 {
            var j: usize = 0;
            while j<graphs.len() {
                models.push(model_ops(graphs[j],functions,j));
                j += 1;
            }
        }
        self.models = models;
        self.turns = turns;
        self.logical = logical;
        self.bounds = bounds;
    }
}

// A read of a named scalar snapshots its value. Do not look through
// assignment, a loan of the scalar, or a previous iteration's temporary.
fn read(f: Builder, g: Graph, arg: Node): usize {
    if arg.kind!=1 || arg.children.len()!=0 || !f.temporary(arg.slot) { return g.n; }
    let pc = g.defs[arg.slot]+0;
    if pc>=g.n { return g.n; }
    let b = f.blocks[pc];
    if b.op!=2 || b.target.children.len()!=0 || b.args.len()!=1 { return g.n; }
    let a = b.args[0];
    if a.kind!=2 || a.children.len()!=0 || f.temporary(a.slot) || (f.locals[a.slot].flags & 3)!=0 ||
       !f.locals[a.slot].ty.equals(String.new("usize")) { return g.n; }
    return pc;
}

// Normalize the values of one or two named usize slots and at most one
// literal. Keep the two distinct captures until the physical stability
// check. No source addition is moved, duplicated or reassociated.
pub class Index {
    pub slot: usize;
    pub scale: usize;
    pub second_scale: usize;
    pub paired: bool;
    pub second: usize;
    pub later: usize;
    pub offset: usize;
    pub capture: usize;
    new(no: usize) {
        self.slot = 0;
        self.offset = 0;
        self.scale = 1;
        self.second_scale = 1;
        self.paired = false;
        self.second = 0;
        self.later = no;
        self.capture = no;
    }

    fn shifted(var self, f: Builder, g: Graph, base: Node, delta: Node): bool {
        let pc = read(f,g,base);
        if pc>=g.n || delta.kind!=1 || !f.temporary(delta.slot) || g.defs[delta.slot]>=g.n { return false; }
        let b = f.blocks[g.defs[delta.slot]];
        if b.op!=1 || b.target.children.len()!=0 || b.args.len()!=1 || b.args[0].kind!=3 ||
           !b.args[0].ty.equals(String.new("usize")) { return false; }
        self.slot = f.blocks[pc].args[0].slot+0;
        self.offset = b.args[0].bits as usize;
        self.capture = pc+0;
        return true;
    }

    pub fn same(self, other: Index): bool {
        if self.paired!=other.paired { return false; }
        let aligned = self.slot==other.slot && self.scale==other.scale;
        if !self.paired { return aligned; }
        return (aligned && self.second==other.second && self.second_scale==other.second_scale) ||
               (self.slot==other.second && self.second==other.slot &&
                self.scale==other.second_scale && self.second_scale==other.scale);
    }

    fn two(var self, f: Builder, g: Graph, x: Node, y: Node): bool {
        let first = read(f,g,x);
        let last = read(f,g,y);
        if first>=g.n || last>=g.n { return false; }
        let left = f.blocks[first].args[0].slot;
        let right = f.blocks[last].args[0].slot;
        if left==right { return false; }
        self.slot = left+0;
        self.second = right+0;
        self.capture = first+0;
        self.later = last+0;
        self.paired = true;
        return true;
    }

    fn nested(var self, f: Builder, g: Graph, term: Node, other: Node): bool {
        if term.kind!=1 || term.children.len()!=0 || !f.temporary(term.slot) || g.defs[term.slot]>=g.n ||
           !f.locals[term.slot].ty.equals(String.new("usize")) { return false; }
        let inner = f.blocks[g.defs[term.slot]];
        if inner.op!=6 || inner.target.children.len()!=0 || inner.args.len()!=2 ||
           !inner.name.equals(String.new("+")) { return false; }
        let x = inner.args[0];
        let y = inner.args[1];
        // Exactly two reads and one constant, in either grouping.
        if self.shifted(f,g,x,other) { return self.two(f,g,x,y); }
        if self.shifted(f,g,x,y) { return self.two(f,g,x,other); }
        if self.shifted(f,g,y,x) { return self.two(f,g,y,other); }
        return false;
    }

    // A4 records a checked sum of at most two scaled snapshots and one
    // literal. Never push a multiplication through a sum or move a trap.
    fn term(var self, f: Builder, g: Graph, arg: Node, factor: usize, depth: usize): bool {
        let pc = read(f,g,arg);
        if pc<g.n {
            let slot = f.blocks[pc].args[0].slot;
            if self.capture==g.n {
                self.capture = pc+0;
                self.slot = slot+0;
                self.scale = factor+0;
            } else {
                if self.paired || self.slot==slot { return false; }
                self.paired = true;
                self.later = pc+0;
                self.second = slot+0;
                self.second_scale = factor+0;
            }
            return true;
        }
        if depth==0 || factor!=1 || arg.kind!=1 || arg.children.len()!=0 ||
           !f.temporary(arg.slot) || g.defs[arg.slot]>=g.n ||
           !f.locals[arg.slot].ty.equals(String.new("usize")) { return false; }
        let at = g.defs[arg.slot]+0;
        let b = f.blocks[at];
        if b.target.children.len()!=0 { return false; }
        if b.op==1 && b.args.len()==1 && b.args[0].kind==3 && self.offset==0 &&
           b.args[0].ty.equals(String.new("usize")) {
            self.offset = b.args[0].bits as usize;
            return true;
        }
        if b.op!=6 || b.args.len()!=2 { return false; }
        if b.name.equals(String.new("+")) {
            return self.term(f,g,b.args[0],1,depth-1) && self.term(f,g,b.args[1],1,depth-1);
        }
        if !b.name.equals(String.new("*")) { return false; }
        var side: usize = 0;
        while side<2 {
            let k = g.literal(f,b.args[side],at);
            if k>0 && read(f,g,b.args[1-side])<g.n {
                return self.term(f,g,b.args[1-side],k,0);
            }
            side += 1;
        }
        return false;
    }

    pub fn bind(var self, f: Builder, g: Graph, arg: Node, affine: bool): bool {
        if affine && crate.semantic.stage()>=24 {
            return self.term(f,g,arg,1,5) && self.capture<g.n;
        }
        let pc = read(f,g,arg);
        if pc<g.n {
            self.slot = f.blocks[pc].args[0].slot+0;
            self.capture = pc+0;
            return true;
        }
        if !affine || arg.kind!=1 || arg.children.len()!=0 || !f.temporary(arg.slot) || g.defs[arg.slot]>=g.n { return false; }
        let b = f.blocks[g.defs[arg.slot]];
        if b.op!=6 || b.args.len()!=2 || b.target.children.len()!=0 || !b.name.equals(String.new("+")) ||
           !f.locals[arg.slot].ty.equals(String.new("usize")) { return false; }
        let x = b.args[0];
        let y = b.args[1];
        if self.shifted(f,g,x,y) || self.shifted(f,g,y,x) { return true; }
        if crate.semantic.stage()<17 { return false; }
        return self.two(f,g,x,y) || self.nested(f,g,x,y) || self.nested(f,g,y,x);
    }
}

// A turn consumes bytes held by a caller or by local scratch buffers.
// This nomination says nothing about the behavior of foreign calls.
pub fn turn(f: Builder): u8 {
    if f.blocks.len()==0 || f.blocks.len()>1024 || f.locals.len()>768 ||
       f.parameters.len()==0 || f.parameters.len()>12 || f.result_access!=0 ||
       crate.hir.integer(f.result)>=12 { return 0; }
    var i: usize = 0;
    var loan = false;
    var keyed: u8 = 0;
    while i<f.parameters.len() {
        let local = f.locals[f.parameters[i]];
        if local.ty.equals(String.new("$core_vec<u8>")) {
            if (local.flags & 3)!=1 { return 0; }
            loan = true;
        } else if (local.flags & 3)!=0 || crate.hir.integer(local.ty)>=12 { return 0; }
        if crate.semantic.stage()>=21 && local.ty.equals(String.new("i32")) { keyed = 4; }
        i += 1;
    }
    if loan { return 2 | keyed; }
    // A private buffer and an opaque scalar handle can nominate a transfer.
    // The direction and exact lifetime are checked on both final graphs.
    if crate.semantic.stage()>=22 && f.locals[f.parameters[0]].ty.equals(String.new("i64")) {
        keyed = keyed | 8;
    }
    i = 0;
    while i<f.locals.len() {
        if f.locals[i].ty.equals(String.new("$core_vec<u8>")) { return 1 | keyed; }
        i += 1;
    }
    return 0;
}

// Trace by-value i32 call arguments back through unique copies. A reference
// to one of these locals could change its value without a new definition.
fn parameter(f: Builder, graph: Graph, arg: Node): u16 {
    if arg.kind!=1 || arg.children.len()!=0 { return 0; }
    var slot = arg.slot+0;
    var depth: usize = 0;
    while depth<16 {
        let local = f.locals[slot];
        if (local.flags & 3)!=0 || !local.ty.equals(String.new("i32")) { return 0; }
        var j = graph.uses.starts[slot]+0;
        while j<graph.uses.starts[slot+1] {
            let b = f.blocks[graph.uses.targets[j]];
            if b.kind==7 && (b.op==4 || b.target.slot==slot) { return 0; }
            j += 1;
        }
        if graph.defs[slot]==graph.n {
            var i: usize = 0;
            while i<f.parameters.len() {
                if f.parameters[i]==slot { return (1 as u16) << (i as u16); }
                i += 1;
            }
            return 0;
        }
        if graph.defs[slot]>=graph.n { return 0; }
        let b = f.blocks[graph.defs[slot]];
        if b.target.children.len()!=0 || b.args.len()!=1 || b.args[0].children.len()!=0 ||
           !((b.op==1 && b.args[0].kind==1) || (b.op==2 && b.args[0].kind==2)) { return 0; }
        slot = b.args[0].slot+0;
        depth += 1;
    }
    return 0;
}

// A parameter ordinal is a candidate for a host point key, never proof of
// the host's data structure. The host must bind the same export and ordinal.
pub fn forwarded(f: Builder): u16 {
    if f.parameters.len()>12 || f.blocks.len()>1024 { return 0; }
    let g = Graph.new(f);
    var mask: u16 = 0;
    var i: usize = 0;
    while i<f.blocks.len() {
        let b = f.blocks[i];
        if b.kind==7 && b.op==8 {
            var j: usize = 0;
            while j<b.args.len() {
                mask = mask | parameter(f,g,b.args[j]);
                j += 1;
            }
        }
        i += 1;
    }
    return mask;
}

// Summaries of other bodies are deliberately unavailable here. Nominate
// only the family. SEAL rechecks every argument on the final graphs.
pub fn across_calls(f: Builder, functions: Array<Node>): bool {
    if f.blocks.len()>1024 || f.locals.len()>768 || f.parameters.len()==0 { return false; }
    var length = false;
    var read = false;
    var helper = false;
    var pc: usize = 0;
    while pc<f.blocks.len() {
        let b = f.blocks[pc];
        pc += 1;
        if b.kind!=7 || b.op!=8 { continue; }
        let kind = crate.puro_graph.method(functions[b.slot].name);
        if kind==3 { length = true; }
        if kind==5 { read = true; }
        if kind==0 { helper = true; }
    }
    return length && read && helper;
}

// Look for a fresh work list in a loop. The early graph contributes
// neither a storage decision nor a physical owner number.
pub fn worklist(f: Builder, functions: Array<Node>): bool {
    if f.blocks.len()>1024 || f.locals.len()>768 { return false; }
    var fresh = false;
    var push = false;
    var read = false;
    var back = false;
    var pc: usize = 0;
    while pc<f.blocks.len() {
        let b = f.blocks[pc];
        if b.kind==3 && b.next<=pc { back = true; }
        if b.kind==7 && b.op==14 && f.locals[b.target.slot].ty.equals(String.new("$core_vec<usize>")) { fresh = true; }
        if b.kind==7 && b.op==8 {
            let kind = crate.puro_graph.method(functions[b.slot].name);
            if kind==1 { push = true; }
            if kind==5 { read = true; }
        }
        pc += 1;
    }
    return fresh && push && read && back;
}

// Discover the normal CFG between a proved preheader and a consumer.
// This is a local view of one graph. No block or slot crosses COLI.
// The family proof still has to establish the operations and fault guards.
pub fn fragment(f: Builder, pre: usize, exit: usize, var inside: Array<bool>, var written: Array<bool>): bool {
    if f.blocks.len()>512 || f.locals.len()>384 || pre>=f.blocks.len() ||
       exit>=f.blocks.len() || pre==exit || f.blocks[pre].kind!=3 { return false; }
    while inside.len()<f.blocks.len() { inside.push(false); }
    while written.len()<f.locals.len() { written.push(false); }
    var todo: Array<usize> = [];
    todo.push(f.blocks[pre].next);
    var found = false;
    while todo.len()!=0 {
        let pc = todo[todo.len()-1]+0;
        todo.pop();
        if pc==exit { found = true; continue; }
        if pc==pre || pc>=inside.len() { return false; }
        if inside[pc] { continue; }
        inside[pc] = true;
        let b = f.blocks[pc];
        if b.kind<3 { return false; }
        if b.kind==7 {
            if b.target.children.len()!=0 { return false; }
            written[b.target.slot] = true;
        }
        todo.push(b.next);
        if b.kind==4 { todo.push(b.other); }
    }
    return found;
}

// Propose local initialization sites irrespective of the function entry.
// A proposal carries no claim about which descriptor reaches the loop.
// Limit the number of repeated family proofs on large, unrelated graphs.
pub fn entries(f: Builder, fold: bool): Array<usize> {
    var sites: Array<usize> = [];
    if f.blocks.len()>512 || f.locals.len()>384 { return sites; }
    var pc: usize = 0;
    while pc<f.blocks.len() && sites.len()<32 {
        let b = f.blocks[pc];
        if b.kind==7 && b.target.children.len()==0 && b.args.len()==1 {
            let a = b.args[0];
            if fold && b.op==4 && crate.puro_graph.direct(a,a.slot) ||
               !fold && b.op==1 && a.kind==3 && a.bits==0 && a.ty.equals(String.new("usize")) {
                sites.push(pc+0);
            }
        }
        pc += 1;
    }
    return sites;
}

// Recover the receiver of the first actual length loan. For a seeded
// scan this can be in the loop header, beyond the preheader jump.
pub fn receiver(f: Builder, start: usize): usize {
    var pc = start+0;
    var fuel = f.blocks.len();
    while pc<f.blocks.len() && fuel!=0 {
        fuel -= 1;
        let b = f.blocks[pc];
        if b.kind<3 || b.kind==4 { break; }
        if b.kind==7 && b.op==4 {
            if b.args.len()==1 && crate.puro_graph.direct(b.args[0],b.args[0].slot) {
                return b.args[0].slot;
            }
            break;
        }
        pc = b.next;
    }
    return f.locals.len();
}

// Model operations, independent of receiver spelling and route names.
// 1 snapshot, 2 field store, 4 indexed observation, 8 construction,
// 16 text receiver, 32 recursive writer, 64 collection insertion.
pub fn model_ops(f: Builder, functions: Array<Node>, index: usize): u8 {
    var mask: u8 = 0;
    var recursive = false;
    if f.parameters.len()!=0 && f.locals[f.parameters[f.parameters.len()-1]].ty.equals(String.new("str")) {
        mask = 16;
    }
    for k in f.blocks {
        if k.kind!=7 { continue; }
        if k.op==14 { mask = mask | 8; }
        if k.op==1 && k.target.children.len()!=0 { mask = mask | 2; }
        if k.op!=8 { continue; }
        if k.slot==index { recursive = true; }
        let name = functions[k.slot].name;
        let op = crate.puro_graph.method(name);
        if op==3 || op==5 { mask = mask | 4; }
        if op==1 { mask = mask | 64; }
        if crate.ir_text.starts(name,"$core_vec.copy$") { mask = mask | 1; }
    }
    if recursive && (mask & 64)!=0 { mask = mask | 32; }
    return mask;
}
