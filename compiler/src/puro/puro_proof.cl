// Translation validation for the closed unsigned wrapping fragment.
// Zero means unknown. Literal n is n+1, inputs and interned expression IDs
// occupy disjoint ranges above the largest possible literal.
use core.string.String;
use crate.hir.Node;
use crate.flow.{Block,Builder};

fn limit(): u128 { return 18446744073709551616; }

class Terms {
    op: Array<u8>;
    left: Array<u128>;
    right: Array<u128>;
    new() {
        let op: Array<u8> = [];
        let left: Array<u128> = [];
        let right: Array<u128> = [];
        self.op = op;
        self.left = left;
        self.right = right;
    }

    pub fn binary(var self, name: String, a: u128, b: u128): u128 {
        if a==0 || b==0 || name.len()!=1 { return 0; }
        let op = name.at(0);
        if op!=43 && op!=45 && op!=42 && op!=38 && op!=124 && op!=94 && op!=60 { return 0; }
        if a<=limit() && b<=limit() {
            let x = a-1;
            let y = b-1;
            let mask = limit()-1;
            if op==43 { return ((x+y) & mask)+1; }
            if op==45 { return ((x+limit()-y) & mask)+1; }
            if op==42 { return ((x*y) & mask)+1; }
            if op==38 { return (x & y)+1; }
            if op==124 { return (x | y)+1; }
            if op==94 { return (x ^ y)+1; }
            return if x<y {2} else {1};
        }
        var i: usize = 0;
        while i<self.op.len() {
            if self.op[i]==op && self.left[i]==a && self.right[i]==b { break; }
            i += 1;
        }
        if i==self.op.len() {
            self.op.push(op);
            self.left.push(a);
            self.right.push(b);
        }
        return limit()*2+(i as u128)+1;
    }
}

class Slot {
    pub scalar: u128;
    pub array: bool;
    pub values: Array<u128>;
    new(scalar: u128) {
        self.scalar = scalar;
        self.array = false;
        let values: Array<u128> = [];
        self.values = values;
    }

    pub fn duplicate(self): Slot {
        var result = Slot.new(self.scalar);
        result.array = self.array;
        if self.array { result.values = self.values.copy(); }
        return result;
    }
}

fn operand(state: Array<Slot>, arg: Node): Slot {
    if arg.kind==1 && arg.slot<state.len() { return state[arg.slot].duplicate(); }
    if arg.kind==3 && crate.hir.integer(arg.ty)<12 && arg.bits<limit() { return Slot.new(arg.bits+1); }
    return Slot.new(0);
}

fn index(state: Array<Slot>, p: Node): usize {
    if p.children.len()==1 && p.children[0].kind==4 && p.children[0].slot<state.len() {
        let term = state[p.children[0].slot].scalar;
        if term!=0 && term<=limit() { return (term-1) as usize; }
    }
    return 18446744073709551615;
}

fn read(state: Array<Slot>, p: Node): Slot {
    if p.slot>=state.len() { return Slot.new(0); }
    if p.children.len()==0 { return state[p.slot].duplicate(); }
    let i = index(state,p);
    if i>=state[p.slot].values.len() { return Slot.new(0); }
    return Slot.new(state[p.slot].values[i]);
}

fn eval_block(state: Array<Slot>, b: Block, var terms: Terms): Slot {
    if b.op==1 && b.args.len()==1 { return operand(state,b.args[0]); }
    if b.op==2 && b.args.len()==1 { return read(state,b.args[0]); }
    if b.op==9 {
        var value = Slot.new(0);
        value.array = true;
        var i: usize = 0;
        while i<b.args.len() {
            let item = operand(state,b.args[i]);
            if item.scalar==0 { return Slot.new(0); }
            value.values.push(item.scalar);
            i += 1;
        }
        return value;
    }
    if b.op==6 && b.args.len()==2 {
        let a = operand(state,b.args[0]);
        let c = operand(state,b.args[1]);
        return Slot.new(terms.binary(b.name,a.scalar,c.scalar));
    }
    return Slot.new(0);
}

fn trace(f: Builder, var terms: Terms, budget: usize): u128 {
    var state: Array<Slot> = [];
    while state.len()<f.locals.len() { state.push(Slot.new(0)); }
    var i: usize = 0;
    while i<f.parameters.len() {
        let p = f.parameters[i];
        if p>=state.len() { return 0; }
        state[p] = Slot.new(limit()+(p as u128)+1);
        i += 1;
    }
    var pc = f.entry+0;
    var steps: usize = 0;
    while steps<budget && pc<f.blocks.len() {
        steps += 1;
        let b = f.blocks[pc];
        if b.kind==2 {
            let result = operand(state,b.target);
            return result.scalar;
        }
        if b.kind==4 {
            let cond = operand(state,b.target);
            if cond.scalar!=1 && cond.scalar!=2 { return 0; }
            pc = if cond.scalar==1 {b.other} else {b.next};
            continue;
        }
        if b.kind==5 {
            var j: usize = 0;
            while j<b.ends.len() {
                if b.ends[j]>=state.len() { return 0; }
                state[b.ends[j]] = Slot.new(0);
                j += 1;
            }
        } else if b.kind==6 {
            let value = read(state,b.target);
            if !value.array && value.scalar==0 { return 0; }
        } else if b.kind==7 {
            let value = eval_block(state,b,terms);
            let dst = b.target.slot;
            if dst>=state.len() || (!value.array && value.scalar==0) { return 0; }
            if b.target.children.len()==0 { state[dst] = value; }
            else {
                let k = index(state,b.target);
                if value.scalar==0 || k>=state[dst].values.len() { return 0; }
                var array = state[dst].duplicate();
                array.values[k] = value.scalar;
                state[dst] = array;
            }
        } else if b.kind!=3 { return 0; }
        pc = b.next;
    }
    return 0;
}

pub fn equivalent(source: Builder, candidate: Builder, budget: usize): bool {
    var terms = Terms.new();
    let result = trace(source,terms,budget);
    return result!=0 && result==trace(candidate,terms,budget);
}
