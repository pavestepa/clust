// Large plain values are passed through caller-owned storage. Retain the
// copy unless both the origin and the lifetime of the argument are known.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.hir.Node;
use crate.ir_types.reference;
use crate.ir_text.{id,number,starts};
use crate.live.Liveness;
use crate.nominals.Registry;
use crate.provenance.contains;

fn source(block: Block, absent: usize): usize {
    if block.kind!=7 || block.target.children.len()!=0 || block.args.len()!=1 { return absent; }
    let arg = block.args[0];
    if (block.op==1 && arg.kind==1) || ((block.op==2 || block.op==3) && arg.children.len()==0) {
        return arg.slot;
    }
    return absent;
}

fn liveness(f: Builder): Liveness {
    var live = Liveness.new();
    var drops: Array<bool> = [];
    while drops.len()<f.locals.len() { drops.push(false); }
    live.analyze(f,drops);
    return live;
}

fn unique(roots: Array<usize>, root: usize, live: Liveness, pc: usize): bool {
    var i: usize = 0;
    while i<roots.len() {
        if roots[i]==root && live.active(pc,i) { return false; }
        i += 1;
    }
    return true;
}

fn clear(f: Builder, start: usize, end: usize, local: usize): bool {
    var pc = start;
    var steps: usize = 0;
    while steps<64 {
        if pc==end { return true; }
        let block = f.blocks[pc];
        if crate.validation.uses(block,local) { return false; }
        if block.kind!=3 && (block.kind!=7 || block.target.slot==local) { return false; }
        pc = block.next;
        steps += 1;
    }
    return false;
}

pub class Plan {
    // Parameter indices, followed by local indices offset by the local count.
    pub roots: Array<usize>;
    pub skip: Array<bool>;
    pub promoted: Array<usize>;
    new() {
        let roots: Array<usize> = [];
        let skip: Array<bool> = [];
        let promoted: Array<usize> = [];
        self.roots = roots;
        self.skip = skip;
        self.promoted = promoted;
    }

    pub fn aliased(self, local: usize): bool {
        return local<self.roots.len() && self.roots[local]<2*self.roots.len();
    }

    pub fn binding(self, local: usize): String {
        let index = self.roots[local];
        if index<self.roots.len() { return id("%a",index); }
        return id("%l",index-self.roots.len());
    }

    pub fn analyze(var self, f: Builder, types: Registry, allowed: Array<usize>, written: Array<bool>, first: bool) {
        let n = f.locals.len();
        var i: usize = 0;
        var relevant = false;
        while i<n {
            if reference(f.locals[i],types)!=0 { relevant = true; break; }
            i += 1;
        }
        if !relevant { return; }
        let live = liveness(f);
        var assignments: Array<usize> = [];
        var whole: Array<usize> = [];
        var definition: Array<usize> = [];
        var borrowed: Array<bool> = [];
        i = 0;
        while i<n {
            let param = contains(f.parameters,i) && (f.locals[i].flags & 4)==0 && reference(f.locals[i],types)!=0;
            self.roots.push(if param {i} else {2*n});
            assignments.push(0);
            whole.push(0);
            borrowed.push(false);
            definition.push(f.blocks.len());
            i += 1;
        }
        i = 0;
        while i<f.blocks.len() {
            self.skip.push(false);
            let block = f.blocks[i];
            if block.kind==7 {
                let d = block.target.slot;
                let count = assignments[d]+1; assignments[d] = count;
                if block.target.children.len()==0 { let all = whole[d]+1; whole[d] = all; definition[d] = i; }
                if block.op!=2 && block.op!=3 && block.op!=18 {
                    var j: usize = 0;
                    while j<block.args.len() {
                        if block.args[j].kind==2 { borrowed[block.args[j].slot] = true; }
                        j += 1;
                    }
                }
            }
            i += 1;
        }
        var changed = true;
        while changed {
            changed = false;
            i = 0;
            while i<f.blocks.len() {
                let block = f.blocks[i];
                let src = source(block,n);
                let d = block.target.slot;
                if src<n && self.roots[src]<n && !self.aliased(d) && assignments[d]==1 &&
                   ((f.locals[d].flags & 4)==0 || !borrowed[d]) && (f.locals[d].flags & 3)==0 &&
                   f.locals[d].ty.equals(f.locals[src].ty) && !contains(f.parameters,d) && !written[d] {
                    let root = self.roots[src];
                    self.roots[d] = root;
                    self.skip[i] = true;
                    changed = true;
                }
                i += 1;
            }
        }
        i = 0;
        while i<f.blocks.len() {
            let block = f.blocks[i];
            let src = source(block,n);
            let d = block.target.slot;
            if src<n && self.roots[src]<n && !self.aliased(d) && whole[d]==1 &&
               (f.locals[d].flags & 7)==4 && f.locals[d].ty.equals(f.locals[src].ty) &&
               !borrowed[d] && !contains(f.parameters,d) && !written[d] {
                let root = self.roots[src]+0;
                if (first || contains(allowed,root)) && !contains(self.promoted,root) &&
                   unique(self.roots,root,live,block.next) {
                    self.promoted.push(root+0);
                    self.roots[d] = root;
                    self.skip[i] = true;
                }
            }
            i += 1;
        }
        if first { return; }
        i = 0;
        while i<f.blocks.len() {
            let block = f.blocks[i];
            if block.kind==7 && block.op==8 {
                var j: usize = 0;
                while j<block.args.len() {
                    let arg = block.args[j];
                    j += 1;
                    if arg.kind!=1 { continue; }
                    let d = arg.slot;
                    if self.aliased(d) || whole[d]!=1 || assignments[d]!=1 || borrowed[d] ||
                       reference(f.locals[d],types)==0 { continue; }
                    let pc = definition[d];
                    let src = source(f.blocks[pc],n);
                    if src==n || src==d || self.aliased(src) || contains(f.parameters,src) ||
                       (f.locals[src].flags & 3)!=0 || !f.locals[src].ty.equals(f.locals[d].ty) || borrowed[src] ||
                       live.active(block.next,src) || live.active(block.other,src) { continue; }
                    var uses: usize = 0;
                    var k: usize = 0;
                    while k<f.blocks.len() {
                        if crate.validation.uses(f.blocks[k],d) { uses += 1; }
                        k += 1;
                    }
                    if uses==1 && clear(f,f.blocks[pc].next,i,src) {
                        self.roots[d] = n+src;
                        self.skip[pc] = true;
                    }
                }
            }
            i += 1;
        }
    }
}

fn exclude(value: Node, var blocked: Array<bool>) {
    if value.kind==3 && starts(value.ty,"fn") { blocked[value.bits as usize] = true; }
}

pub fn indirect(graphs: Array<Builder>): Array<bool> {
    var blocked: Array<bool> = [];
    while blocked.len()<graphs.len() { blocked.push(false); }
    var i: usize = 0;
    while i<graphs.len() {
        let f = graphs[i];
        var j: usize = 0;
        while j<f.blocks.len() {
            let block = f.blocks[j];
            if block.kind==7 {
                if block.op==19 || (block.op==8 && (f.locals[block.target.slot].flags & 3)!=0) { blocked[block.slot] = true; }
                var k: usize = 0;
                while k<block.args.len() { exclude(block.args[k],blocked); k += 1; }
            } else if block.kind==2 || block.kind==4 { exclude(block.target,blocked); }
            j += 1;
        }
        i += 1;
    }
    return blocked;
}

pub fn plan(graphs: Array<Builder>, types: Registry, effects: Array<bool>, foreign: Array<bool>): Array<Plan> {
    let blocked = indirect(graphs);
    var plans: Array<Plan> = [];
    var any = false;
    var i: usize = 0;
    while i<graphs.len() {
        var result = Plan.new();
        let f = graphs[i];
        var written: Array<bool> = [];
        while written.len()<f.locals.len() { written.push(false); }
        let allowed: Array<usize> = [];
        if !blocked[i] && !effects[i] && !foreign[i] {
            result.analyze(f,types,allowed,written,true);
            if result.promoted.len()!=0 { any = true; }
        }
        plans.push(result);
        i += 1;
    }
    if any {
        i = 0;
        while i<graphs.len() {
            let f = graphs[i];
            let live = liveness(f);
            var j: usize = 0;
            while j<f.blocks.len() {
                let block = f.blocks[j];
                if block.kind==7 && block.op==8 && plans[block.slot].promoted.len()!=0 {
                    var k: usize = 0;
                    while k<block.args.len() {
                        let p = graphs[block.slot].parameters[k];
                        let arg = block.args[k];
                        if contains(plans[block.slot].promoted,p) && (arg.kind!=1 ||
                           (f.locals[arg.slot].flags & 3)!=0 || live.active(block.next,arg.slot) || live.active(block.other,arg.slot)) {
                            plans.set(block.slot,Plan.new());
                            break;
                        }
                        k += 1;
                    }
                }
                j += 1;
            }
            i += 1;
        }
    }
    var final_plans: Array<Plan> = [];
    i = 0;
    while i<graphs.len() {
        let f = graphs[i];
        var written: Array<bool> = [];
        while written.len()<f.locals.len() { written.push(false); }
        var j: usize = 0;
        while j<f.blocks.len() {
            let block = f.blocks[j];
            if block.kind==7 && block.op==8 && plans[block.slot].promoted.len()!=0 {
                var k: usize = 0;
                while k<block.args.len() {
                    if block.args[k].kind==1 && contains(plans[block.slot].promoted,graphs[block.slot].parameters[k]) {
                        written[block.args[k].slot] = true;
                    }
                    k += 1;
                }
            }
            j += 1;
        }
        var result = Plan.new();
        if !effects[i] { result.analyze(f,types,plans[i].promoted,written,false); }
        final_plans.push(result);
        i += 1;
    }
    return final_plans;
}
