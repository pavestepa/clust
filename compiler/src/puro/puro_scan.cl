// Symbolic execution of a single immutable byte scan. Undefined values
// cannot be read. Each back edge must reestablish the entire invariant.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.hir.Node;
use crate.ir_text.starts;

// 1 buffer, 2 start, 3 needle, 4 zero, 5 one, 6 unit, 7 index,
// 8 matches, 9 incremented count, 10 length, 11 in bounds, 12 slot,
// 13 byte, 14 match, 15 incremented index.
class Trace {
    pub fold: bool;
    pub checked: bool;
    pub data_bits: Array<u128>;
    pub fault: usize;
    pub values: Array<u8>;
    pub pc: usize;
    pub yes: usize;
    pub no: usize;
    pub inside: bool;
    new(pc: usize, values: Array<u8>) {
        self.fold = false;
        self.checked = false;
        self.fault = 0;
        var bits: Array<u128> = [];
        while bits.len()<values.len() { bits.push(0); }
        self.data_bits = bits;
        self.pc = pc;
        self.values = values;
        self.yes = 0;
        self.no = 0;
        self.inside = false;
    }

    pub fn fork(self, pc: usize): Trace {
        var next = Trace.new(pc,self.values.copy());
        next.inside = self.inside;
        next.fold = self.fold;
        next.checked = self.checked;
        next.fault = self.fault;
        next.data_bits = self.data_bits.copy();
        return next;
    }

    fn operand(self, a: Node): u8 {
        if a.kind==1 { return self.values[a.slot]; }
        if a.kind!=3 { return 0; }
        if a.ty.equals(String.new("()")) { return 6; }
        if crate.hir.integer(a.ty)<12 && a.bits<=1 { return 4+(a.bits as u8); }
        if self.fold && crate.hir.integer(a.ty)<12 { return 16; }
        return 0;
    }

    fn detail(self, a: Node): u128 {
        if a.kind==3 { return a.bits; }
        if a.kind==1 || a.kind==2 { return self.data_bits[a.slot]; }
        return 0;
    }

    fn data(self, p: Node): bool {
        return p.kind==2 && p.children.len()==1 && p.children[0].kind==1 && self.values[p.slot]==1;
    }

    fn evaluate(var self, b: Block, functions: Array<Node>, views: Array<bool>): u8 {
        if b.args.len()==0 { return 0; }
        let a = b.args[0];
        if self.fold && (b.op==1 || b.op==2) {
            var bits = self.detail(a);
            if b.op==2 && self.values[a.slot]==12 && a.children.len()>=1 && a.children[0].kind==1 {
                if a.children.len()==1 { bits = 0; }
                else if a.children.len()==2 && a.children[1].kind==2 { bits = (a.children[1].slot+1) as u128; }
                else { return 0; }
                self.data_bits[b.target.slot] = bits;
                return 13;
            }
            self.data_bits[b.target.slot] = bits;
        }
        if b.op==1 { return self.operand(a); }
        if b.op==4 && (self.data(a) || (a.children.len()==0 && self.values[a.slot]==1)) { return 1; }
        if b.op==2 {
            if a.children.len()==0 { return self.values[a.slot]; }
            if self.values[a.slot]==12 && a.children.len()==1 && a.children[0].kind==1 { return 13; }
        }
        if b.op==8 && self.data(a) {
            if !views[b.slot] && b.args.len()==1 && starts(functions[b.slot].name,"$core_vec.len$") { return 10; }
            if self.inside && views[b.slot] && b.args.len()==2 && self.operand(b.args[1])==7 &&
               starts(functions[b.slot].name,"$core_vec.at$") { return 12; }
        }
        if b.op==6 {
            let x = self.operand(a);
            let y = self.operand(b.args[1]);
            if self.fold && x==17 && y==13 && b.name.len()==1 {
                let op = b.name.at(0);
                if self.checked && op==43 {
                    if !self.inside || self.fault!=0 { return 0; }
                    self.fault = self.pc+1;
                } else if op!=38 && op!=124 && op!=94 && (self.checked || (op!=43 && op!=45 && op!=42)) { return 0; }
                let bits = self.detail(b.args[1])*256+(op as u128);
                self.data_bits[b.target.slot] = bits;
                return 18;
            }
            if x==7 && y==10 && b.name.equals(String.new("<")) { return 11; }
            if ((x==13 && y==3) || (x==3 && y==13)) && b.name.equals(String.new("==")) { return 14; }
            if self.inside && y==5 && b.name.equals(String.new("+")) {
                if x==7 { return 15; }
                if x==8 { return 9; }
            }
        }
        return 0;
    }

    // Stop codes are 1 for the header, 10+symbol for a branch and
    // 40+symbol for a return. Exhausting the bound rejects the candidate.
    pub fn walk(var self, f: Builder, functions: Array<Node>, views: Array<bool>, header: usize): u8 {
        var fuel: usize = 192;
        while fuel>0 {
            if self.pc==header { return 1; }
            let b = f.blocks[self.pc];
            if b.kind==2 { return 40+self.operand(b.target); }
            if b.kind==4 {
                self.yes = b.next;
                self.no = b.other;
                return 10+self.operand(b.target);
            }
            if b.kind==5 {
                var j: usize = 0;
                while j<b.ends.len() { self.values[b.ends[j]] = 0; j += 1; }
            } else if b.kind==7 && b.target.children.len()==0 {
                let v = self.evaluate(b,functions,views);
                if v==0 { return 0; }
                self.values[b.target.slot] = v;
            } else if b.kind!=3 && (b.kind!=6 || b.target.children.len()!=0) { return 0; }
            self.pc = b.next;
            fuel -= 1;
        }
        return 0;
    }
}

fn loop_proof(start: Trace, f: Builder, functions: Array<Node>, views: Array<bool>, header: usize, index: usize, count: usize): u8 {
    let n = f.locals.len();
    if start.values[index]!=2 || !f.locals[index].ty.equals(String.new("usize")) { return 0; }
    var step = start.fork(header);
    step.values[index] = 7;
    if count<n {
        if start.values[count]!=4 || !f.locals[count].ty.equals(String.new("usize")) { return 0; }
        step.values[count] = 8;
    }
    let invariant = step.values.copy();
    if step.walk(f,functions,views,f.blocks.len())!=21 { return 0; }
    var done = step.fork(step.no);
    if done.walk(f,functions,views,f.blocks.len())!=(if count<n {48} else {50}) { return 0; }
    step.pc = step.yes;
    step.inside = true;
    if step.walk(f,functions,views,header)!=24 { return 0; }
    var side: usize = 0;
    while side<2 {
        let pc = if side==0 {step.yes} else {step.no};
        var edge = step.fork(pc);
        if count==n && side==0 {
            if edge.walk(f,functions,views,f.blocks.len())!=47 { return 0; }
        } else {
            if edge.walk(f,functions,views,header)!=1 || edge.values[index]!=15 { return 0; }
            edge.values[index] = 7;
            if count<n {
                if edge.values[count]!=(if side==0 {9} else {8}) { return 0; }
                edge.values[count] = 8;
            }
            var i: usize = 0;
            while i<n {
                if invariant[i]!=0 && invariant[i]!=edge.values[i] { return 0; }
                i += 1;
            }
        }
        side += 1;
    }
    return if count<n {3} else {2};
}

pub fn prove(f: Builder, functions: Array<Node>, views: Array<bool>): u8 {
    if f.blocks.len()>192 { return 0; }
    var state: Array<u8> = [];
    var writes: Array<usize> = [];
    var jumps: Array<bool> = [];
    var i: usize = 0;
    while i<f.locals.len() {
        let local = f.locals[i];
        let mode = local.flags & 3;
        let ty = local.ty;
        if mode==2 || (crate.hir.integer(ty)>=12 && !ty.equals(String.new("bool")) && !ty.equals(String.new("()")) &&
            !(mode==1 && crate.ir_types.vector(ty))) { return 0; }
        state.push(0);
        writes.push(0);
        i += 1;
    }
    state[f.parameters[0]] = 1;
    state[f.parameters[1]] = 2;
    state[f.parameters[2]] = 3;
    while jumps.len()<f.blocks.len() { jumps.push(false); }
    let seed = Trace.new(f.entry,state);
    var header = f.blocks.len();
    i = 0;
    while i<f.blocks.len() {
        let b = f.blocks[i];
        if b.kind==3 {
            if jumps[b.next] && header==f.blocks.len() {
                var trial = seed.fork(f.entry);
                if trial.walk(f,functions,views,b.next)==1 { header = b.next; }
            }
            jumps[b.next] = true;
        }
        if b.kind==7 {
            let total = writes[b.target.slot]+1;
            writes[b.target.slot] = total;
        }
        i += 1;
    }
    if header==f.blocks.len() { return 0; }
    var prefix = seed.fork(f.entry);
    if prefix.walk(f,functions,views,header)!=1 { return 0; }
    var changes: Array<usize> = [];
    i = 0;
    while i<writes.len() {
        if writes[i]>=2 && prefix.values[i]!=0 { changes.push(i); }
        i += 1;
    }
    if changes.len()==1 { return loop_proof(prefix,f,functions,views,header,changes[0],f.locals.len()); }
    if changes.len()!=2 { return 0; }
    let first = loop_proof(prefix,f,functions,views,header,changes[0],changes[1]);
    if first!=0 { return first; }
    return loop_proof(prefix,f,functions,views,header,changes[1],changes[0]);
}

// Folds extend the scan invariant with one scalar accumulator. Tags 16,
// 17 and 18 denote an arbitrary integer seed, the current prefix and its
// update. The payload records the operator and optional field number.
pub class Fold {
    pub op: u8;
    pub seed: u128;
    pub field: usize;
    pub source: usize;
    pub site: usize;
    new() { self.op = 0; self.seed = 0; self.field = 0; self.source = 0; self.site = 0; }
}

fn recurrence(start: Trace, f: Builder, functions: Array<Node>, views: Array<bool>, header: usize, k: usize, acc: usize, var out: Fold): bool {
    if start.values[k]!=4 || !f.locals[k].ty.equals(String.new("usize")) || !f.locals[acc].ty.equals(f.result) { return false; }
    let seed = start.values[acc];
    if seed!=4 && seed!=5 && seed!=16 { return false; }
    var step = start.fork(header);
    step.values[k] = 7;
    step.values[acc] = 17;
    if step.walk(f,functions,views,f.blocks.len())!=21 { return false; }
    var exit_path = step.fork(step.no);
    if exit_path.walk(f,functions,views,f.blocks.len())!=57 { return false; }
    step.pc = step.yes;
    step.inside = true;
    if step.walk(f,functions,views,header)!=1 || step.values[k]!=15 || step.values[acc]!=18 { return false; }
    var i: usize = 0;
    while i<start.values.len() {
        let v = start.values[i];
        if i!=k && i!=acc && v!=0 && (step.values[i]!=v || (v==16 && step.data_bits[i]!=start.data_bits[i])) { return false; }
        i += 1;
    }
    let code = step.data_bits[acc];
    let op = (code%256) as u8;
    if step.fault!=0 && (op!=43 || crate.hir.integer(f.result)<6) { return false; }
    out.op = op;
    out.field = (code/256) as usize;
    out.seed = start.data_bits[acc];
    out.site = step.fault;
    return true;
}

fn prove_fold(f: Builder, functions: Array<Node>, views: Array<bool>, checked: bool, var out: Fold) {
    if f.blocks.len()>192 { return; }
    var state: Array<u8> = [];
    var writes: Array<usize> = [];
    var jumps: Array<bool> = [];
    var i: usize = 0;
    while i<f.locals.len() {
        let local = f.locals[i];
        let mode = local.flags & 3;
        let ty = local.ty;
        if mode==2 || (crate.hir.integer(ty)>=12 && !ty.equals(String.new("bool")) && !ty.equals(String.new("()")) &&
            !(mode==1 && (crate.ir_types.vector(ty) || starts(ty,"(")))) { return; }
        state.push(0);
        writes.push(0);
        i += 1;
    }
    state[f.parameters[0]] = 1;
    while jumps.len()<f.blocks.len() { jumps.push(false); }
    var seed = Trace.new(f.entry,state);
    seed.fold = true;
    seed.checked = checked;
    var header = f.blocks.len();
    i = 0;
    while i<f.blocks.len() {
        let b = f.blocks[i];
        if b.kind==3 {
            if jumps[b.next] && header==f.blocks.len() {
                var trial = seed.fork(f.entry);
                if trial.walk(f,functions,views,b.next)==1 { header = b.next; }
            }
            jumps[b.next] = true;
        }
        if b.kind==7 {
            let total = writes[b.target.slot]+1;
            writes[b.target.slot] = total;
        }
        i += 1;
    }
    if header==f.blocks.len() || seed.walk(f,functions,views,header)!=1 { return; }
    var changes: Array<usize> = [];
    i = 0;
    while i<writes.len() {
        if writes[i]>=2 && seed.values[i]!=0 { changes.push(i); }
        i += 1;
    }
    if changes.len()!=2 { return; }
    if !recurrence(seed,f,functions,views,header,changes[0],changes[1],out) {
        recurrence(seed,f,functions,views,header,changes[1],changes[0],out);
    }
}

fn cleanup(f: Builder, start: usize): bool {
    var pc = start;
    var left = f.blocks.len();
    while left>0 {
        let b = f.blocks[pc];
        if b.kind!=5 && b.kind!=3 { return b.kind==1; }
        pc = b.next;
        left -= 1;
    }
    return false;
}

fn forwarded(f: Builder, n: usize): usize {
    if f.blocks.len()>32 { return n; }
    let param = f.parameters[0];
    let ty = f.locals[param].ty;
    var aliases: Array<bool> = [];
    while aliases.len()<f.locals.len() {
        let local = f.locals[aliases.len()];
        let mode = local.flags & 3;
        if !(mode==1 && local.ty.equals(ty)) && !(mode==0 && local.ty.equals(f.result)) { return n; }
        aliases.push(false);
    }
    aliases[param] = true;
    var pc = f.entry+0;
    var left = f.blocks.len();
    var target = n;
    var result = f.locals.len();
    while left>0 {
        let b = f.blocks[pc];
        if b.kind==2 && b.target.kind==1 && b.target.slot==result { return target; }
        if b.kind==5 {
            var i: usize = 0;
            while i<b.ends.len() {
                if b.ends[i]==result { return n; }
                aliases[b.ends[i]] = false;
                i += 1;
            }
        } else if b.kind==7 && b.target.children.len()==0 && b.args.len()==1 && cleanup(f,b.other) {
            let arg = b.args[0];
            if target!=n {
                // A named scalar result may pass through plain copies.
                // Keep exactly one chain and reject projections or effects.
                if arg.slot!=result || arg.children.len()!=0 ||
                   !((b.op==1 && arg.kind==1) || (b.op==2 && arg.kind==2)) { return n; }
                result = b.target.slot;
            } else {
                if !crate.puro_graph.direct(arg,arg.slot) || !aliases[arg.slot] { return n; }
                if b.op==4 { aliases[b.target.slot] = true; }
                else if b.op==8 { target = b.slot; result = b.target.slot; }
                else { return n; }
            }
        } else if b.kind!=3 { return n; }
        pc = b.next;
        left -= 1;
    }
    return n;
}

pub fn summaries(graphs: Array<Builder>, functions: Array<Node>, views: Array<bool>, effects: Array<bool>, foreign: Array<bool>, checked: bool): Array<Fold> {
    let n = graphs.len();
    var result: Array<Fold> = [];
    var edges: Array<usize> = [];
    var i: usize = 0;
    while i<n {
        let f = graphs[i];
        var fold = Fold.new();
        var to = n;
        if !effects[i] && !foreign[i] && !views[i] && f.parameters.len()==1 && crate.hir.integer(f.result)<12 &&
           (f.locals[f.parameters[0]].flags & 3)==1 && crate.ir_types.vector(f.locals[f.parameters[0]].ty) {
            prove_fold(f,functions,views,checked,fold);
            fold.source = i;
            if fold.op==0 { to = forwarded(f,n); }
        }
        edges.push(to);
        result.push(fold);
        i += 1;
    }
    var changed = true;
    while changed {
        changed = false;
        i = 0;
        while i<n {
            let to = edges[i];
            if to<n && result[i].op==0 && result[to].op!=0 {
                var item = Fold.new();
                item.op = result[to].op;
                item.seed = result[to].seed;
                item.field = result[to].field;
                item.source = result[to].source;
                item.site = result[to].site;
                result[i] = item;
                changed = true;
            }
            i += 1;
        }
    }
    return result;
}


// A local fold may be seeded from the pushed values when the original
// loop has no observable output except the final accumulator. The empty
// vector still runs the original test and zero iterations of the body.
pub class LocalFold {
    pub entry: usize;
    pub result: usize;
    pub op: u8;
    pub initial: u128;
    new() { self.entry = 0; self.result = 0; self.op = 0; self.initial = 0; }

    pub fn prove(var self, f: Builder, functions: Array<Node>, views: Array<bool>, g: crate.puro_graph.Graph,
                 root: usize, element: String, length: usize, at: usize, checked: bool, var projection: Fold): bool {
        if length>=g.n { return false; }
        let prev = g.prev;
        var header = length;
        var fuel: usize = 32;
        while fuel>0 && prev.starts[header]+1==prev.starts[header+1] {
            header = prev.targets[prev.starts[header]];
            fuel -= 1;
        }
        if prev.starts[header]+2!=prev.starts[header+1] { return false; }
        let a = prev.targets[prev.starts[header]];
        let b = prev.targets[prev.starts[header]+1];
        if f.blocks[a].kind!=3 || f.blocks[b].kind!=3 { return false; }
        var cycle: Array<bool> = [];
        var writes: Array<usize> = [];
        var values: Array<u8> = [];
        while cycle.len()<g.n { cycle.push(false); }
        while values.len()<f.locals.len() { values.push(0); }
        var pc = header;
        var test = false;
        fuel = 128;
        while fuel>0 {
            if cycle[pc] || pc==f.entry || (pc!=header && prev.starts[pc]+1!=prev.starts[pc+1]) { return false; }
            cycle[pc] = true;
            let block = f.blocks[pc];
            if block.kind==4 && !test && block.next!=block.other { test = true; }
            else if block.kind==7 && block.target.children.len()==0 {
                let k = block.target.slot;
                let local = f.locals[k];
                if (local.flags & 3)==0 && crate.hir.integer(local.ty)>=12 &&
                   !local.ty.equals(String.new("bool")) && !local.ty.equals(String.new("()")) { return false; }
                if crate.provenance.contains(writes,k) { return false; }
                writes.push(k);
            } else if block.kind==5 {
                var j: usize = 0;
                while j<block.ends.len() {
                    if !crate.provenance.contains(writes,block.ends[j]) { return false; }
                    j += 1;
                }
            } else if !(block.kind==6 && block.target.children.len()==0) && !(block.kind==3 && block.next==header) { return false; }
            pc = block.next;
            if pc==header { break; }
            fuel -= 1;
        }
        if pc!=header || !cycle[length] || !cycle[at] || !test || cycle[a]==cycle[b] { return false; }
        self.entry = if cycle[a] {b} else {a};
        pc = self.entry;
        fuel = 48;
        while fuel>0 && prev.starts[pc]+1==prev.starts[pc+1] {
            let prior = prev.targets[prev.starts[pc]];
            let block = f.blocks[prior];
            if block.kind==7 && block.target.children.len()==0 {
                let k = block.target.slot;
                if (f.locals[k].flags & 3)!=0 || crate.hir.integer(f.locals[k].ty)>=12 ||
                   (block.op!=1 && block.op!=2) { break; }
            } else if block.kind!=5 { break; }
            pc = prior;
            fuel -= 1;
        }
        var prefix = Trace.new(pc,values);
        prefix.fold = true;
        if prefix.walk(f,functions,views,header)!=1 { return false; }
        var carried: Array<usize> = [];
        var i: usize = 0;
        while i<writes.len() {
            if prefix.values[writes[i]]!=0 { carried.push(writes[i]+0); }
            i += 1;
        }
        if carried.len()!=2 { return false; }
        i = 0;
        while i<2 {
            let index = carried[i];
            let acc = carried[1-i];
            i += 1;
            if prefix.values[index]!=4 || !f.locals[index].ty.equals(String.new("usize")) || crate.hir.integer(f.locals[acc].ty)>=12 { continue; }
            var empty: Array<u8> = [];
            while empty.len()<f.locals.len() { empty.push(0); }
            var step = Trace.new(header,empty);
            step.fold = true;
            step.checked = checked;
            step.values[root] = 1;
            step.values[index] = 7;
            step.values[acc] = 17;
            if step.walk(f,functions,views,g.n)!=21 { continue; }
            step.inside = true;
            step.pc = step.yes;
            if step.walk(f,functions,views,header)!=1 || step.values[index]!=15 || step.values[acc]!=18 { return false; }
            let part = (step.data_bits[acc]/256) as usize;
            if part==0 && !f.locals[acc].ty.equals(element) { return false; }
            if part!=0 && (!starts(element,"(") || part>64) { return false; }
            if step.fault!=0 && crate.hir.integer(f.locals[acc].ty)<6 { return false; }
            projection.field = part;
            var j: usize = 0;
            while j<writes.len() {
                let k = writes[j];
                var u = g.uses.starts[k]+0;
                while u<g.uses.starts[k+1] {
                    let pos = g.uses.targets[u];
                    let read = f.blocks[pos];
                    if !cycle[pos] && (k!=acc || read.kind!=7 || read.op!=2 ||
                       read.args[0].slot!=acc || read.args[0].children.len()!=0) { return false; }
                    u += 1;
                }
                j += 1;
            }
            self.result = acc;
            self.op = (step.data_bits[acc]%256) as u8;
            self.initial = prefix.data_bits[acc];
            return true;
        }
        return false;
    }
}
