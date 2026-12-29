// Deterministic bounded selection. Adjacent alternatives for one owner
// read the same preceding row. Ties keep the earlier choice.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.ir_text.starts;
use crate.puro_demand.Demand;

pub class Candidate {
    pub owner: usize;
    pub cost: usize;
    pub benefit: usize;
    new(owner: usize, cost: usize, benefit: usize) {
        self.owner = owner;
        self.cost = cost;
        self.benefit = benefit;
    }
}

pub fn choose(choices: Array<Candidate>, budget: usize): u128 {
    if choices.len()==0 { return 0; }
    var score: Array<usize> = [];
    var bits: Array<u128> = [];
    while score.len()<=budget { score.push(0); bits.push(0); }
    let one: u128 = 1;
    var i: usize = 0;
    while i<choices.len() && i<128 {
        var end = i+1;
        while end<choices.len() && end<128 && choices[end].owner==choices[i].owner { end += 1; }
        var cap = budget+1;
        while cap>0 {
            cap -= 1;
            var best = score[cap]+0;
            var mask = bits[cap]+0;
            var j = i+0;
            while j<end {
                let c = choices[j];
                if cap>=c.cost {
                    let before = cap-c.cost;
                    let limit: usize = 18446744073709551615;
                    let total = if limit-score[before]<c.benefit {limit} else {score[before]+c.benefit};
                    if total>best { best = total; mask = bits[before] | (one << (j as u128)); }
                }
                j += 1;
            }
            score[cap] = best;
            bits[cap] = mask;
        }
        i = end;
    }
    i = 0;
    while score[i]!=score[budget] { i += 1; }
    return bits[i];
}

pub fn selected(mask: u128, i: usize): bool {
    return i<128 && ((mask >> (i as u128)) & 1)!=0;
}

pub fn predicate(functions: Array<Node>, f: Builder, d: Demand, index: usize): bool {
    if !f.result.equals(String.new("bool")) || f.blocks.len()>192 { return false; }
    var i: usize = 0;
    while i<f.parameters.len() {
        let p = f.parameters[i];
        if f.locals[p].ty.equals(String.new("str")) && d.kind[d.base[index]+p]==3 { break; }
        i += 1;
    }
    if i==f.parameters.len() { return false; }
    var read = false;
    i = 0;
    while i<f.blocks.len() {
        let b = f.blocks[i];
        i += 1;
        if b.kind!=7 { continue; }
        if b.op==6 && b.name.equals(String.new("str_byte_at")) { read = true; }
        if b.op==8 && !starts(functions[b.slot].name,"$core_vec.at$") && !starts(functions[b.slot].name,"$core_vec.len$") { return false; }
        if b.op==19 || b.op==20 || b.op==21 { return false; }
    }
    return read;
}

fn literal(arg: Node): bool {
    return arg.kind==3 && crate.hir.integer(arg.ty)<12;
}

pub fn literals(graphs: Array<Builder>, calls: Array<usize>, views: Array<bool>): Array<u64> {
    var masks: Array<u64> = [];
    var i: usize = 0;
    while i<calls.len() {
        if calls[i]>=2 && calls[i]<=8 { masks.push(18446744073709551615); }
        else { masks.push(0); }
        i += 1;
    }
    i = 0;
    while i<graphs.len() {
        let f = graphs[i];
        var state: Array<u8> = [];
        while state.len()<f.locals.len() { state.push(0); }
        var j: usize = 0;
        while j<f.blocks.len() {
            let b = f.blocks[j];
            if b.kind==7 {
                let k = b.target.slot;
                if state[k]==0 && b.op==1 && literal(b.args[0]) { state[k] = 1; }
                else { state[k] = 2; }
            }
            j += 1;
        }
        j = 0;
        while j<f.blocks.len() {
            let b = f.blocks[j];
            j += 1;
            if b.kind!=7 || b.op!=8 || views[b.slot] || masks[b.slot]==0 { continue; }
            var k: usize = 0;
            let one: u64 = 1;
            var mask: u64 = 0;
            while k<b.args.len() && k<64 {
                let arg = b.args[k];
                if literal(arg) || (arg.kind==1 && state[arg.slot]==1) { mask = mask | (one << (k as u64)); }
                k += 1;
            }
            let common = masks[b.slot] & mask;
            masks[b.slot] = common;
        }
        i += 1;
    }
    return masks;
}

pub fn leaf(functions: Array<Node>, f: Builder, mask: u64): bool {
    if mask==0 || f.blocks.len()>512 { return false; }
    let n = f.locals.len();
    var sources: Array<usize> = [];
    var operands: Array<usize> = [];
    while sources.len()<n { sources.push(n); }
    var i: usize = 0;
    while i<f.blocks.len() {
        let b = f.blocks[i];
        i += 1;
        if b.kind!=7 { continue; }
        if b.op==19 || b.op==20 || b.op==21 || (b.op==8 && !starts(functions[b.slot].name,"$core_vec.")) { return false; }
        if b.op==6 && b.args[1].kind==1 {
            let op = b.name;
            if op.equals(String.new("/")) || op.equals(String.new("%")) || op.equals(String.new(">")) ||
               op.equals(String.new("<")) || op.equals(String.new("<=")) || op.equals(String.new(">=")) {
                operands.push(b.args[1].slot);
            }
        }
        if (b.op==1 && b.args[0].kind==1) || (b.op==2 && b.args[0].children.len()==0) {
            sources[b.target.slot] = b.args[0].slot;
        }
    }
    i = 0;
    while i<operands.len() {
        var slot = operands[i]+0;
        var depth: usize = 0;
        while depth<8 && slot<n {
            var j: usize = 0;
            while j<f.parameters.len() && j<64 {
                if f.parameters[j]==slot && (f.locals[slot].flags & 3)==0 && ((mask >> (j as u64)) & 1)!=0 { return true; }
                j += 1;
            }
            slot = sources[slot];
            depth += 1;
        }
        i += 1;
    }
    return false;
}
