// May-live owner roots must be retired on every reachable exit.
// An operation produces its destination only on success. Calls transfer
// their arguments even on unwind. A projected move retains the root.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.nominals.Registry;
use crate.modules.ModuleDecl;

fn mask(id: usize): u64 {
    let one: u64 = 1;
    return one << (id%64);
}

fn set(var bits: Array<u64>, id: usize, active: bool) {
    let word = id/64;
    let old = bits[word];
    bits[word] = if active {old | mask(id)} else {old & !mask(id)};
}

pub fn consumes(block: Block, success: bool): bool {
    let op = block.op;
    if op==8 || op==20 { return true; }
    if !success { return false; }
    if op==1 || op==9 || op==10 || op==15 || op==19 { return true; }
    return op==5 && (block.name.equals(String.new("raw_initialize")) || block.name.equals(String.new("storage_initialize")) ||
        block.name.equals(String.new("storage_replace")) || block.name.equals(String.new("storage_detach")) ||
        block.name.equals(String.new("task_join")) || block.name.equals(String.new("task_cancel")));
}

fn apply_edge(var bits: Array<u64>, block: Block, owned: Array<bool>, success: bool) {
    var i: usize = 0;
    if block.kind==5 {
        while i<block.ends.len() { set(bits,block.ends[i],false); i += 1; }
    }
    if block.kind!=7 { return; }
    if success && block.op==3 && block.args[0].children.len()==0 { set(bits,block.args[0].slot,false); }
    if consumes(block,success) {
        i = if block.op==20 {1} else {0};
        while i<block.args.len() {
            let arg = block.args[i];
            if arg.kind==1 && owned[arg.slot] { set(bits,arg.slot,false); }
            i += 1;
        }
    }
    if success && owned[block.target.slot] { set(bits,block.target.slot,true); }
}

class Work {
    bits: Array<u64>;
    reached: Array<bool>;
    pub queue: Array<usize>;
    pub width: usize;
    new(body: Builder, owned: Array<bool>) {
        let words = (owned.len()+63)/64;
        self.width = words;
        var bits: Array<u64> = [];
        while bits.len()<words*body.blocks.len() { bits.push(0); }
        var reached: Array<bool> = [];
        while reached.len()<body.blocks.len() { reached.push(false); }
        reached[body.entry] = true;
        var i: usize = 0;
        while i<body.parameters.len() {
            let local = body.parameters[i];
            if owned[local] { set(bits,body.entry*words*64+local,true); }
            i += 1;
        }
        let queue: Array<usize> = [body.entry];
        self.queue = queue;
        self.bits = bits;
        self.reached = reached;
    }

    pub fn copy_into(self, id: usize, var working: Array<u64>) {
        var i: usize = 0;
        while i<self.width { working[i] = self.bits[id*self.width+i]; i += 1; }
    }

    pub fn visit(var self, target: usize, working: Array<u64>) {
        var changed = !self.reached[target];
        var i: usize = 0;
        while i<self.width {
            let index = target*self.width+i;
            let union_bits = self.bits[index] | working[i];
            if union_bits!=self.bits[index] {
                self.bits[index] = union_bits;
                changed = true;
            }
            i += 1;
        }
        if changed {
            self.reached[target] = true;
            self.queue.push(target);
        }
    }
}

// Call only after the structural checks. Return the first failing exit
// in breadth-first order, or the block count when every exit is clean.
pub fn leaked(body: Builder, types: Registry, items: Array<ModuleDecl>): usize {
    var owned: Array<bool> = [];
    var any = false;
    var i: usize = 0;
    while i<body.locals.len() {
        let local = body.locals[i];
        let owner = (local.flags & 3)==0 && (crate.reachability.properties(local.ty,types,items) & 4)!=0;
        if owner { any = true; }
        owned.push(owner);
        i += 1;
    }
    if !any { return body.blocks.len(); }
    var work = Work.new(body,owned);
    var bits: Array<u64> = [];
    while bits.len()<work.width { bits.push(0); }
    i = 0;
    while i<work.queue.len() {
        let id = work.queue[i];
        let block = body.blocks[id];
        work.copy_into(id,bits);
        if block.kind==1 || block.kind==2 {
            if block.kind==2 && block.target.kind==1 { set(bits,block.target.slot,false); }
            var j: usize = 0;
            while j<bits.len() {
                if bits[j]!=0 { return id; }
                j += 1;
            }
        }
        if block.kind>=3 {
            apply_edge(bits,block,owned,true);
            work.visit(block.next,bits);
        }
        if block.kind==4 || block.kind>=6 {
            work.copy_into(id,bits);
            apply_edge(bits,block,owned,block.next==block.other);
            work.visit(block.other,bits);
        }
        i += 1;
    }
    return body.blocks.len();
}
