// Local def-use chains for a freshly constructed vector. Losing track of
// any transfer or borrow disqualifies the region from private storage.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.calls.Edges;
use crate.hir.Node;
use crate.ir_text.starts;
use crate.provenance.contains;

pub fn direct(a: Node, slot: usize): bool {
    return a.kind==2 && a.slot==slot && a.children.len()==1 && a.children[0].kind==1;
}

fn touch(var list: Edges, var last: Array<usize>, pc: usize, k: usize) {
    if last[k]!=pc {
        last[k] = pc;
        list.add(k);
    }
}

fn uses(var list: Edges, var last: Array<usize>, pc: usize, a: Node) {
    if a.kind!=1 && a.kind!=2 { return; }
    touch(list,last,pc,a.slot);
    var j: usize = 0;
    while j<a.children.len() {
        if a.children[j].kind==4 { touch(list,last,pc,a.children[j].slot); }
        j += 1;
    }
}

pub class Site {
    pub loan: usize;
    pub call: usize;
    pub target: usize;
    pub arg: usize;
    pub kind: u8;
    new(loan: usize, call: usize, target: usize, arg: usize, kind: u8) {
        self.loan = loan;
        self.call = call;
        self.target = target;
        self.arg = arg;
        self.kind = kind;
    }
}

pub fn method(name: String): u8 {
    if starts(name,"$core_vec.push$") { return 1; }
    if starts(name,"$core_vec.reserve$") { return 2; }
    if starts(name,"$core_vec.len$") { return 3; }
    if starts(name,"$core_vec.set$") { return 4; }
    if starts(name,"$core_vec.at$") { return 5; }
    if starts(name,"$core_vec.__index_write$") { return 6; }
    if starts(name,"$core_vec.capacity$") { return 7; }
    return 0;
}

fn plain(b: Block): bool { return b.kind==7 && b.target.children.len()==0; }

pub class Graph {
    pub defs: Array<usize>;
    pub uses: Edges;
    pub prev: Edges;
    pub n: usize;
    new(f: Builder) {
        let n = f.blocks.len();
        var defs: Array<usize> = [];
        var last: Array<usize> = [];
        while defs.len()<f.locals.len() { defs.push(n); last.push(n); }
        var edges = Edges.new();
        var reads = Edges.new();
        var i: usize = 0;
        while i<n {
            let b = f.blocks[i];
            if b.kind>=3 { edges.add(b.next); }
            if b.kind==4 || b.kind>=6 { edges.add(b.other); }
            edges.finish();
            if b.kind==7 {
                let k = b.target.slot;
                if defs[k]==n { defs[k] = i; }
                else { defs[k] = n+1; }
            }
            if !plain(b) { uses(reads,last,i,b.target); }
            var j: usize = 0;
            while j<b.args.len() { uses(reads,last,i,b.args[j]); j += 1; }
            reads.finish();
            i += 1;
        }
        // Edges.reverse assumes a square relation. Invert the rectangular
        // block-to-local incidence matrix with explicit local offsets.
        var starts: Array<usize> = [0];
        while starts.len()<=f.locals.len() { starts.push(0); }
        i = 0;
        while i<reads.targets.len() {
            let k = reads.targets[i]+1;
            let v = starts[k]+1;
            starts[k] = v;
            i += 1;
        }
        i = 1;
        while i<starts.len() {
            let offset = starts[i-1]+starts[i];
            starts[i] = offset;
            i += 1;
        }
        var cursor = starts.copy();
        var targets: Array<usize> = [];
        while targets.len()<reads.targets.len() { targets.push(0); }
        i = 0;
        while i<n {
            var j = reads.starts[i]+0;
            while j<reads.starts[i+1] {
                let local = reads.targets[j];
                let pos = cursor[local]+0;
                targets[pos] = i;
                cursor[local] = pos+1;
                j += 1;
            }
            i += 1;
        }
        var links = Edges.new();
        links.starts = starts;
        links.targets = targets;
        self.uses = links;
        self.defs = defs;
        self.prev = edges.reverse();
        self.n = n;
    }

    pub fn single(self, k: usize): usize {
        if self.uses.starts[k]+1!=self.uses.starts[k+1] { return self.n; }
        return self.uses.targets[self.uses.starts[k]];
    }

    pub fn fresh(self, f: Builder, functions: Array<Node>, alloc: usize): usize {
        return self.constructed(f,functions,alloc,false);
    }

    pub fn constructed(self, f: Builder, functions: Array<Node>, alloc: usize, record: bool): usize {
        let receiver = f.blocks[alloc].target.slot;
        if !plain(f.blocks[alloc]) || self.defs[receiver]!=alloc || self.uses.starts[receiver]+2!=self.uses.starts[receiver+1] { return self.n; }
        let init = f.blocks[f.blocks[alloc].next];
        if !plain(init) || init.op!=8 || init.args.len()==0 || init.args[0].kind!=2 ||
           init.args[0].slot!=receiver || init.args[0].children.len()!=0 { return self.n; }
        if record {
            if !crate.construction_state.method(functions[init.slot].name,String.new("$init")) { return self.n; }
        } else if !starts(functions[init.slot].name,"$core_vec.$init$") || init.args.len()!=1 { return self.n; }
        var def = init.next+0;
        let done = f.blocks[def];
        if !plain(done) || done.op!=15 || done.args[0].kind!=1 || done.args[0].slot!=receiver { return self.n; }
        var i: usize = 0;
        while i<32 {
            let k = f.blocks[def].target.slot;
            if self.defs[k]!=def || (f.locals[k].flags & 3)!=0 || !f.locals[k].ty.equals(f.locals[receiver].ty) { return self.n; }
            let at = self.single(k);
            if at==self.n { return def; }
            let b = f.blocks[at];
            if !plain(b) { return self.n; }
            if (b.op==3 && b.args[0].slot==k && b.args[0].children.len()==0) ||
               (b.op==1 && b.args[0].kind==1 && b.args[0].slot==k) { def = at; }
            else { return def; }
            i += 1;
        }
        return self.n;
    }

    pub fn sites(self, f: Builder, functions: Array<Node>, root: usize, var sites: Array<Site>): bool {
        var i = self.uses.starts[root]+0;
        while i<self.uses.starts[root+1] {
            let at = self.uses.targets[i];
            let b = f.blocks[at];
            if !plain(b) || b.op!=4 || b.args[0].slot!=root || b.args[0].children.len()!=0 { return false; }
            let alias = b.target.slot;
            let pc = self.single(alias);
            if self.defs[alias]!=at || pc==self.n { return false; }
            let call = f.blocks[pc];
            if !plain(call) || call.op!=8 { return false; }
            var arg = call.args.len();
            var j: usize = 0;
            while j<call.args.len() {
                if direct(call.args[j],alias) {
                    if arg!=call.args.len() { return false; }
                    arg = j+0;
                }
                j += 1;
            }
            if arg==call.args.len() { return false; }
            sites.push(Site.new(at,pc,call.slot,arg,method(functions[call.slot].name)));
            i += 1;
        }
        return true;
    }

    pub fn copied(self, f: Builder, call: usize, fields: bool): bool {
        let slot = f.blocks[call].target.slot;
        if self.defs[slot]!=call { return false; }
        var i = self.uses.starts[slot]+0;
        while i<self.uses.starts[slot+1] {
            let b = f.blocks[self.uses.targets[i]];
            if !plain(b) || b.op!=2 { return false; }
            let p = b.args[0];
            if p.slot!=slot || !direct(p,slot) && (!fields || p.children.len()==0 || p.children[0].kind!=1) { return false; }
            var j: usize = 1;
            while j<p.children.len() {
                if p.children[j].kind!=2 { return false; }
                j += 1;
            }
            i += 1;
        }
        return true;
    }

    pub fn literal(self, f: Builder, arg: Node, pc: usize): usize {
        if arg.kind==1 && self.single(arg.slot)==pc && self.defs[arg.slot]<self.n {
            let b = f.blocks[self.defs[arg.slot]];
            if plain(b) && b.op==1 && b.args[0].kind==3 && crate.hir.integer(b.args[0].ty)<12 &&
               b.args[0].bits<=18446744073709551615 { return b.args[0].bits as usize; }
        }
        if arg.kind==3 && crate.hir.integer(arg.ty)<12 && arg.bits<=18446744073709551615 { return arg.bits as usize; }
        return 0;
    }

    fn guarded(self, f: Builder, push: usize, reserve: usize, lengths: Array<usize>, width: usize): usize {
        let b = f.blocks[reserve];
        if b.args.len()!=2 { return 0; }
        let count = self.literal(f,b.args[1],reserve);
        if count==0 || count>2048/width { return 0; }
        var pc = push;
        var cmp = self.n+0;
        var length = self.n+0;
        var fuel: usize = 32;
        while fuel>0 && pc!=f.entry && self.prev.starts[pc]+1==self.prev.starts[pc+1] {
            let prev = self.prev.targets[self.prev.starts[pc]];
            let step = f.blocks[prev];
            if step.kind==4 && step.target.kind==1 && step.next==pc && cmp==self.n && self.single(step.target.slot)==prev {
                cmp = self.defs[step.target.slot];
                if cmp>=self.n { return 0; }
            } else if step.kind==7 && step.next==pc {
                if prev==cmp && step.op==6 && step.name.equals(String.new("<")) && step.args[0].kind==1 &&
                   self.single(step.args[0].slot)==prev && self.literal(f,step.args[1],prev)==count {
                    length = self.defs[step.args[0].slot];
                    if length>=self.n { return 0; }
                } else if step.op==8 && prev==length && contains(lengths,prev) { return count; }
                else if step.op!=4 && !(step.op==1 && step.args[0].kind==3) { return 0; }
            } else if step.kind!=3 && step.kind!=5 { return 0; }
            pc = prev;
            fuel -= 1;
        }
        return 0;
    }

    pub fn bounded(self, f: Builder, def: usize, sites: Array<Site>, width: usize,
                   loops: Array<crate.puro_ranges.Cycle>, exact: usize): usize {
        var pushes: Array<usize> = [];
        var lengths: Array<usize> = [];
        var reserve = self.n+0;
        var i: usize = 0;
        while i<sites.len() {
            let site = sites[i];
            if site.arg!=0 { return 0; }
            if site.kind==1 { pushes.push(site.call); }
            else if site.kind==2 && reserve==self.n { reserve = site.call; }
            else if site.kind==3 { lengths.push(site.call); }
            else if site.kind==5 { if !self.copied(f,site.call,false) { return 0; } }
            else if site.kind!=4 { return 0; }
            i += 1;
        }
        if pushes.len()==0 { return 0; }
        if reserve!=self.n {
            if pushes.len()!=1 { return 0; }
            return self.guarded(f,pushes[0],reserve,lengths,width);
        }
        let limit: usize = if width<=8 {32} else {256/width};
        if pushes.len()==1 {
            let n = if exact!=0 {exact} else {crate.puro_ranges.cardinality(f,def,pushes[0],self.prev,loops)};
            if n>limit { return 0; }
            if n!=0 { return n; }
        }
        var incoming: Array<usize> = [];
        while incoming.len()<self.n { incoming.push(0); }
        var work: Array<usize> = [];
        var counts: Array<usize> = [0];
        work.push(f.blocks[def].next);
        var max: usize = 0;
        i = 0;
        while i<work.len() {
            let at = work[i]+0;
            let count = counts[i]+0;
            i += 1;
            if at==def || incoming[at]>count { continue; }
            incoming[at] = count+1;
            let n = if contains(pushes,at) {count+1} else {count};
            if n>limit { return 0; }
            if max<n { max = n; }
            let b = f.blocks[at];
            if b.kind>=3 { work.push(b.next); counts.push(n); }
            if b.kind==4 || b.kind>=6 { work.push(b.other); counts.push(n); }
        }
        return max;
    }
}
