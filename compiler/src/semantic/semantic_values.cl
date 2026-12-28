// Abstract interpretation of a closed loop. A symbol names a mathematical
// value, not a local. Unknown inputs and unmodelled instructions stop the
// proof. The first run may assume contracts, the physical run must check them.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.hir.Node;
use crate.puro_graph.{Graph,direct,method};
use crate.ir_body.Body;
use crate.ir_module.Module;
use crate.ir_format.fmt1;
use crate.ir_text.{id,number};

// 0 unknown, 1 input array, 2 length, 3 usize zero, 4 usize one, 5 u64 zero,
// 6 i, 7 total, 8 i < length, 9 i + 1, 10 element loan, 11 selected unsigned value,
// 12 widened value, 13 next total. Symbols used by independent updates:
// 14 position column, 15 n+i, 16 position loan, 17 position byte,
// 18 widened position, 19 velocity loan, 20 velocity byte, 21 widened
// velocity, 22 sum, 23 mask, 24 masked sum, 25 new position, 26 store,
// 27 one-based weight, 28 weighted byte.
fn literal(a: Node): u8 {
    if a.kind!=3 { return 0; }
    if a.ty.equals(String.new("usize")) && a.bits<=1 { return 3+(a.bits as u8); }
    if a.ty.equals(String.new("u64")) && a.bits==0 { return 5; }
    if a.ty.equals(String.new("u32")) && a.bits==255 { return 23; }
    return 0;
}

fn pair(x: u8, y: u8, a: u8, b: u8): bool {
    return (x==a && y==b) || (x==b && y==a);
}

fn binary(op: String, x: u8, y: u8, role: u8): u8 {
    if (x==6 && y==2 && op.equals(String.new("<"))) ||
       (y==6 && x==2 && op.equals(String.new(">"))) { return 8; }
    if op.equals(String.new("+")) {
        if pair(x,y,6,4) { return 9; }
        if role==0 && pair(x,y,7,12) { return 13; }
        if role==1 && pair(x,y,2,6) { return 15; }
        if role==1 && pair(x,y,18,21) { return 22; }
        if role==2 && pair(x,y,7,28) { return 13; }
    }
    if role==1 && pair(x,y,22,23) && op.equals(String.new("&")) { return 24; }
    if role==2 && pair(x,y,12,27) && op.equals(String.new("*")) { return 28; }
    return 0;
}

class State {
    pub tags: Array<u8>;
    pub pc: usize;
    pub last: usize;
    pub inside: bool;
    // 0 byte sum, 1 independent update, 2 weighted reduction.
    pub role: u8;
    pub stored: bool;
    pub typed: bool;
    pub access: usize;
    pub projection: usize;
    pub fixed: Array<bool>;
    fuel: usize;

    new(f: Builder) {
        var tags: Array<u8> = [];
        while tags.len()<f.locals.len() { tags.push(0); }
        self.tags = tags;
        self.pc = f.entry;
        self.last = f.entry;
        self.inside = false;
        self.role = 0;
        self.stored = false;
        self.typed = false;
        self.access = f.blocks.len();
        self.projection = f.blocks.len();
        let fixed: Array<bool> = [];
        self.fixed = fixed;
        self.fuel = f.blocks.len();
    }

    pub fn value(self, a: Node): u8 {
        if a.kind==3 { return literal(a); }
        if a.kind!=1 || a.children.len()!=0 { return 0; }
        return self.tags[a.slot];
    }

    fn evaluate(self, b: Block, functions: Array<Node>, views: Array<bool>): u8 {
        if b.args.len()==0 { return 0; }
        let a = b.args[0];
        if b.op==1 && b.args.len()==1 { return self.value(a); }
        if b.op==2 && a.kind==2 && b.args.len()==1 {
            let item = self.tags[a.slot];
            if a.children.len()==0 { return item; }
            if self.typed && item==10 && a.children[0].kind==1 {
                var j: usize = 1;
                while j<a.children.len() {
                    if a.children[j].kind!=2 { return 0; }
                    j += 1;
                }
                return 11;
            }
            if direct(a,a.slot) {
                if item==10 { return 11; }
                if item==16 { return 17; }
                if item==19 { return 20; }
            }
        }
        if b.op==4 && b.args.len()==1 && direct(a,a.slot) && self.tags[a.slot]==1 { return 1; }
        if self.role!=0 && b.op==4 && b.args.len()==1 && a.kind==2 && a.children.len()==0 &&
           self.tags[a.slot]==14 { return 14; }
        if self.role!=0 && b.op==8 && direct(a,a.slot) {
            let op = method(functions[b.slot].name);
            if op==5 && b.args.len()==2 && (views.len()==0 || views[b.slot]) {
                let at = self.value(b.args[1]);
                if self.tags[a.slot]==14 && at==6 && !self.stored { return 16; }
                if self.role==1 && self.tags[a.slot]==1 && at==15 { return 19; }
            }
            if self.role==1 && self.tags[a.slot]==14 && op==4 && b.args.len()==3 &&
               (views.len()==0 || !views[b.slot]) && !self.stored &&
               self.value(b.args[1])==6 && self.value(b.args[2])==25 { return 26; }
        }
        if self.role==0 && b.op==8 && direct(a,a.slot) && self.tags[a.slot]==1 {
            let op = method(functions[b.slot].name);
            if op==3 && b.args.len()==1 && (views.len()==0 || !views[b.slot]) { return 2; }
            if op==5 && b.args.len()==2 && self.inside && self.value(b.args[1])==6 &&
               (views.len()==0 || views[b.slot]) { return 10; }
        }
        if b.op==7 && b.args.len()==1 && self.value(a)==11 && b.name.equals(String.new("u64")) { return 12; }
        if b.op==7 && b.args.len()==1 && self.role!=0 {
            let item = self.value(a);
            if self.role==1 && b.name.equals(String.new("u32")) {
                if item==17 { return 18; }
                if item==20 { return 21; }
            }
            if self.role==1 && item==24 && b.name.equals(String.new("u8")) { return 25; }
            if self.role==2 && b.name.equals(String.new("u64")) {
                if item==17 { return 12; }
                if item==9 { return 27; }
            }
        }
        if b.op==6 && b.args.len()==2 { return binary(b.name,self.value(a),self.value(b.args[1]),self.role); }
        return 0;
    }

    // Stop at the next control instruction. Only declared carried slots can
    // have two definitions. Every other value comes from this path or a seed.
    pub fn path(var self, f: Builder, functions: Array<Node>, views: Array<bool>, stop: u8): bool {
        while self.fuel!=0 && self.pc<f.blocks.len() {
            self.fuel -= 1;
            let b = f.blocks[self.pc];
            self.last = self.pc;
            self.pc = b.next;
            if b.kind==stop { return true; }
            if b.kind==5 {
                var j: usize = 0;
                while j<b.ends.len() {
                    let k = b.ends[j];
                    let local = f.locals[k];
                    if (local.flags & 3)==0 && crate.hir.integer(local.ty)>=12 &&
                       !local.ty.equals(String.new("bool")) && !local.ty.equals(String.new("()")) { return false; }
                    self.tags[k] = 0;
                    j += 1;
                }
            } else if b.kind==6 && b.target.children.len()==0 {
                continue;
            } else if b.kind==7 && b.target.children.len()==0 {
                let v = self.evaluate(b,functions,views);
                let dst = b.target.slot;
                if v==0 || (self.fixed.len()!=0 && self.fixed[dst]) { return false; }
                if (v==1 || v==14) && (b.op!=4 || (f.locals[dst].flags & 3)==0) { return false; }
                if self.typed && v==10 {
                    if !self.inside || b.op!=8 || self.access!=f.blocks.len() { return false; }
                    self.access = self.last;
                }
                if self.typed && v==11 && b.op==2 && b.args[0].children.len()!=0 {
                    if !self.inside || self.access==f.blocks.len() || self.projection!=f.blocks.len() ||
                       b.args[0].slot!=f.blocks[self.access].target.slot { return false; }
                    let ty = f.locals[dst].ty;
                    if !ty.equals(String.new("u8")) && !ty.equals(String.new("u16")) &&
                       !ty.equals(String.new("u32")) { return false; }
                    self.projection = self.last;
                }
                if v==26 {
                    if b.op!=8 || self.stored { return false; }
                    self.stored = true;
                }
                self.tags[dst] = v;
            } else { return false; }
        }
        return false;
    }
}

pub class Sum {
    pub valid: bool;
    pub index: usize;
    pub total: usize;
    pub start: usize;
    pub head: usize;
    pub fragment: bool;
    pub continuation: usize;
    pub anchor: usize;
    pub access: usize;
    pub projection: usize;
    new() {
        self.valid = false;
        self.index = 0;
        self.total = 0;
        self.start = 0;
        self.head = 0;
        self.fragment = false;
        self.continuation = 0;
        self.anchor = 0;
        self.access = 0;
        self.projection = 0;
    }
}

// Infer the loop-carried slots by their definitions. The header must test
// the current index before any read. The false branch must return exactly
// the incoming total. The true branch must reestablish both recurrences.
pub fn reduce(f: Builder, functions: Array<Node>, views: Array<bool>, var result: Sum) {
    if !crate.semantic_match.input(f) { return; }
    induction(f,functions,views,false,result);
}

// The historical byte observer remains separate. Only this entry can
// generalize a sum to one unsigned field of an immutable input element.
pub fn typed_input(f: Builder): bool {
    if f.parameters.len()!=1 || f.blocks.len()>512 || f.locals.len()>384 ||
       !f.result.equals(String.new("u64")) { return false; }
    let arg = f.locals[f.parameters[0]];
    return (arg.flags & 3)==1 && crate.ir_types.vector(arg.ty) && !crate.semantic_match.input(f);
}

pub fn typed(f: Builder, functions: Array<Node>, views: Array<bool>, var result: Sum) {
    if !typed_input(f) { return; }
    induction(f,functions,views,true,result);
    if result.valid || crate.semantic.stage()<29 { return; }
    let sites = crate.lira.entries(f,false);
    var k: usize = 0;
    while k<sites.len() {
        local_sum(f,functions,views,result,sites[k]);
        if result.valid { return; }
        k += 1;
    }
}

// Bind only the two local seeds. Mutable scalars in earlier branches
// need no induction tags and may be used again by the continuation.
pub fn local_sum(f: Builder, functions: Array<Node>, views: Array<bool>, var result: Sum, anchor: usize) {
    var w = crate.semantic_match.Walk.new(f);
    w.pc = anchor;
    if !w.seed(f,"usize") { return; }
    let index = w.dst+0;
    if !w.seed(f,"u64") { return; }
    let total = w.dst+0;
    if !w.next(f,3) { return; }
    let data = crate.lira.receiver(f,w.pc);
    if !crate.seal.entry(f,anchor,w.last,data) { return; }
    let g = Graph.new(f);
    var state = State.new(f);
    state.typed = true;
    state.tags[data] = 1;
    state.pc = w.pc;
    state.last = w.last;
    var k: usize = 0;
    while k<f.locals.len() {
        state.fixed.push(k!=index && k!=total && g.defs[k]>=g.n);
        k += 1;
    }
    transition(f,functions,views,true,result,state,index,total,anchor);
}

fn induction(f: Builder, functions: Array<Node>, views: Array<bool>, typed: bool, var result: Sum) {
    if f.parameters.len()!=1 || !f.result.equals(String.new("u64")) { return; }
    let g = Graph.new(f);
    let n = f.locals.len();
    var index = n+0;
    var total = n+0;
    var k: usize = 0;
    while k<n {
        if g.defs[k]>g.n {
            let slot = f.locals[k];
            if (slot.flags & 3)!=0 { return; }
            if slot.ty.equals(String.new("usize")) && index==n { index = k+0; }
            else if slot.ty.equals(String.new("u64")) && total==n { total = k+0; }
            else { return; }
        }
        k += 1;
    }
    if index==n || total==n { return; }
    var state = State.new(f);
    state.typed = typed;
    state.tags[f.parameters[0]] = 1;
    if !state.path(f,functions,views,3) || state.tags[index]!=3 || state.tags[total]!=5 { return; }
    transition(f,functions,views,typed,result,state,index,total,f.blocks.len());
}

fn transition(f: Builder, functions: Array<Node>, views: Array<bool>, typed: bool, var result: Sum,
              var state: State, index: usize, total: usize, anchor: usize) {
    let n = f.locals.len();
    result.anchor = anchor;
    result.start = state.last;
    result.head = state.pc;
    state.tags[index] = 6;
    state.tags[total] = 7;
    let seeds = state.tags.copy();
    if !state.path(f,functions,views,4) || state.value(f.blocks[state.last].target)!=8 ||
       state.tags[index]!=6 || state.tags[total]!=7 { return; }
    let exit = f.blocks[state.last].other+0;
    var branch = state.tags.copy();
    state.inside = true;
    if !state.path(f,functions,views,3) || state.pc!=result.head || state.tags[index]!=9 || state.tags[total]!=13 { return; }
    var k: usize = 0;
    while k<n {
        if k!=index && k!=total && seeds[k]!=0 && state.tags[k]!=seeds[k] { return; }
        k += 1;
    }
    state.tags = branch;
    state.pc = exit;
    state.inside = false;
    if typed && (state.projection==f.blocks.len() || state.access==f.blocks.len()) { return; }
    if anchor<f.blocks.len() || !state.path(f,functions,views,2) || state.value(f.blocks[state.last].target)!=7 {
        // Only the typed emitter restores both locals and rechecks the
        // source header. A byte observer used as a summary must still
        // return exactly the aggregate, including through forwarding.
        if !typed || crate.semantic.stage()<28 ||
           !crate.seal.fragment(f,result.start,exit,total,index,n) { return; }
        result.fragment = true;
        result.continuation = exit;
    }
    result.access = state.access;
    result.projection = state.projection;
    result.index = index;
    result.total = total;
    result.valid = true;
}

pub fn select(var b: Body, var m: Module, f: Builder, functions: Array<Node>, trials: u8): usize {
    var proof = Sum.new();
    reduce(f,functions,m.views,proof);
    if !proof.valid { return f.blocks.len(); }
    b.out.append_string(fmt1("b~:\n",number(proof.start)));
    let input = id("%a",f.parameters[0]);
    let fn_id = b.index+0;
    if m.explain {
        m.explanation.append_string(fmt1("SEM U1 ~ proved byte sum by induction\n",functions[fn_id].name));
    }
    crate.puro_trials.emit(b,m,proof.head,proof.index,proof.total,input,trials,functions[fn_id].name);
    return proof.start;
}

// Prove a single transition starting at the true successor of i < n.
// The outer proof owns both seeds and verifies the false successor. No
// assignment here can change the input, trip count or an unrelated local.
pub fn iteration(f: Builder, functions: Array<Node>, views: Array<bool>, start: usize, head: usize,
                 data: usize, column: usize, n: usize, index: usize, total: usize): bool {
    let g = Graph.new(f);
    var state = State.new(f);
    state.pc = start;
    state.inside = true;
    let update = total==f.locals.len();
    state.role = if update {1} else {2};
    state.tags[data] = 1;
    state.tags[column] = 14;
    state.tags[n] = 2;
    state.tags[index] = 6;
    if !update { state.tags[total] = 7; }
    var i: usize = 0;
    while i<f.locals.len() {
        let invariant = i==data || i==column || i==n || crate.provenance.contains(f.parameters,i);
        state.fixed.push(invariant || (i!=index && i!=total && g.defs[i]>=g.n));
        i += 1;
    }
    if !state.path(f,functions,views,3) || state.pc!=head || state.tags[index]!=9 { return false; }
    if update { return state.stored; }
    return !state.stored && state.tags[total]==13;
}
