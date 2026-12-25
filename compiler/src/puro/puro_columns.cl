use crate.ir_format.{fmt2,fmt3,fmt5};
// The ordinal of a scalar is stable across producer and consumer graphs.
// Only the union of demanded leaves determines the physical byte offsets.
use core.string.String;
use crate.hir.{Node,integer};
use crate.flow.Builder;
use crate.ir_module.Module;
use crate.puro_graph.{Graph,Site,direct};
use crate.nominals.Registry;
use crate.ir_text.{id,number};
use crate.provenance.contains;
use crate.puro_fields.Summary;

pub fn bit(i: usize): u64 {
    let one: u64 = 1;
    return one << (i as u64);
}

// Shifting by 64 is invalid in checked mode and wraps in unchecked
// mode. A full-width layout has no sentinel bit above its last leaf.
pub fn full_mask(count: usize): u64 {
    if count==64 { return 18446744073709551615; }
    return bit(count)-1;
}

pub fn hex(mask: u64): String {
    var out = String.new("");
    var n: usize = 1;
    var x = mask;
    while x>=16 { n += 1; x /= 16; }
    crate.ir_text.hex(out,mask,n,false);
    return out;
}

pub class Leaf {
    pub path: Array<usize>;
    pub width: usize;
    new(path: Array<usize>, width: usize) { self.path = path; self.width = width; }

    pub fn indices(self): String {
        var out = String.new("");
        var i: usize = 0;
        while i<self.path.len() {
            if i>0 { out.append(", "); }
            out.append_string(number(self.path[i]));
            i += 1;
        }
        return out;
    }
}

pub class Access {
    pub pc: usize;
    pub slot: usize;
    pub field: usize;
    new(pc: usize, slot: usize, field: usize) { self.pc = pc; self.slot = slot; self.field = field; }
}

pub class Snapshot {
    pub slot: usize;
    pub mask: u64;
    new(slot: usize, mask: u64) { self.slot = slot; self.mask = mask; }
}

pub class Reader {
    pub pc: usize;
    pub slot: usize;
    pub arg: usize;
    pub target: usize;
    pub loads: Array<Access>;
    new(pc: usize, slot: usize, arg: usize, target: usize) {
        self.pc = pc;
        self.slot = slot;
        self.arg = arg;
        self.target = target;
        let loads: Array<Access> = [];
        self.loads = loads;
    }
}

pub class Column {
    pub owner: usize;
    pub root: usize;
    pub mask: u64;
    pub width: usize;
    pub bytes: usize;
    pub count: usize;
    pub cost: usize;
    pub leaves: Array<Leaf>;
    pub calls: Array<Access>;
    pub loads: Array<Access>;
    pub snapshots: Array<Snapshot>;
    pub writes: Array<Access>;
    pub readers: Array<Reader>;
    new(owner: usize, root: usize) {
        self.owner = owner;
        self.root = root;
        self.mask = 0;
        self.width = 0;
        self.bytes = 0;
        self.count = 0;
        self.cost = 0;
        let leaves: Array<Leaf> = [];
        let calls: Array<Access> = [];
        let loads: Array<Access> = [];
        let snapshots: Array<Snapshot> = [];
        let readers: Array<Reader> = [];
        self.leaves = leaves;
        self.calls = calls;
        self.loads = loads;
        self.snapshots = snapshots;
        let writes: Array<Access> = [];
        self.writes = writes;
        self.readers = readers;
    }

    pub fn shape(var self, key: String, path: Array<usize>, m: Module, types: Registry): bool {
        if path.len()>8 || self.leaves.len()>=64 { return false; }
        if integer(key)<12 {
            let bytes = crate.ir_types.width(key)/8;
            self.bytes += bytes;
            self.leaves.push(Leaf.new(path.copy(),bytes));
            return true;
        }
        if crate.ir_text.starts(key,"$poly$") || m.drop_for(key)!=0 || m.tracked(key,0)!=0 { return false; }
        let product = types.shape(key);
        let owner = types.find(key);
        let tuple = product<types.products.len();
        if tuple && types.products[product].array || !tuple && owner>=types.instances.len() { return false; }
        let n = if tuple {types.products[product].fields.len()} else {types.instances[owner].fields.len()};
        if n==0 || n>64 { return false; }
        var i: usize = 0;
        while i<n {
            var next = path.copy();
            next.push(i);
            let name = if tuple {crate.expressions.copy_name(types.products[product].fields[i].name)} else {types.field_type(owner,0,i)};
            if !self.shape(name,next,m,types) { return false; }
            i += 1;
        }
        return true;
    }

    pub fn offset(self, field: usize): usize {
        var i: usize = 0;
        var bytes: usize = 0;
        while i<field {
            if (self.mask & bit(i))!=0 { bytes += self.leaves[i].width; }
            i += 1;
        }
        return bytes;
    }

    pub fn pack(var self, mask: u64): bool {
        if mask==0 || (self.mask & mask)!=self.mask || mask>=full_mask(self.leaves.len()) { return false; }
        self.mask = mask;
        let width = self.offset(self.leaves.len());
        self.width = width;
        return true;
    }

    fn find(self, path: Array<usize>): usize {
        var i: usize = 0;
        while i<self.leaves.len() {
            let leaf = self.leaves[i];
            if leaf.path.len()==path.len() {
                var j: usize = 0;
                while j<path.len() && path[j]==leaf.path[j] { j += 1; }
                if j==path.len() { return i; }
            }
            i += 1;
        }
        return i;
    }

    pub fn field(self, f: Builder, pc: usize, k: usize): usize {
        let b = f.blocks[pc];
        let n = self.leaves.len();
        if b.kind!=7 || b.op!=2 || b.target.children.len()!=0 || (f.locals[b.target.slot].flags & 3)!=0 { return n; }
        return self.projection(f,pc,k);
    }

    fn projection(self, f: Builder, pc: usize, k: usize): usize {
        let n = self.leaves.len();
        let p = f.blocks[pc].args[0];
        let owner = (f.locals[k].flags & 3)==0;
        if p.slot!=k || p.children.len()==0 || (!owner && (p.children.len()<2 || p.children[0].kind!=1)) { return n; }
        var path: Array<usize> = [];
        var j: usize = if owner {0} else {1};
        while j<p.children.len() {
            if p.children[j].kind!=2 { return n; }
            path.push(p.children[j].slot);
            j += 1;
        }
        return self.find(path);
    }

    fn reader(self, f: Builder, var plan: Reader): bool {
        if f.blocks.len()>64 || f.locals.len()>64 || integer(f.result)>=12 { return false; }
        var i: usize = 0;
        while i<f.parameters.len() {
            let p = f.locals[f.parameters[i]];
            if i!=plan.arg && ((p.flags & 3)!=0 || integer(p.ty)>=12) { return false; }
            i += 1;
        }
        i = 0;
        while i<f.blocks.len() {
            let b = f.blocks[i];
            if b.kind==7 && (b.op==3 || b.op>7) { return false; }
            i += 1;
        }
        let g = Graph.new(f);
        var todo: Array<usize> = [];
        let root = f.parameters[plan.arg];
        let mode = f.locals[root].flags & 3;
        if mode>1 || g.defs[root]!=g.n { return false; }
        todo.push(root);
        i = 0;
        while i<todo.len() {
            let k = todo[i]+0;
            if (f.locals[k].flags & 3)!=mode { return false; }
            var j = g.uses.starts[k]+0;
            while j<g.uses.starts[k+1] {
                let pc = g.uses.targets[j];
                let b = f.blocks[pc];
                if b.kind!=7 || b.target.children.len()!=0 || b.args.len()==0 { return false; }
                let a = b.args[0];
                let copy = mode==0 && a.slot==k && ((b.op==1 && a.kind==1) || (b.op==2 && a.kind==2 && a.children.len()==0));
                if (copy || (mode==1 && b.op==4 && direct(a,k))) && g.defs[b.target.slot]==pc && !contains(todo,b.target.slot) {
                    todo.push(b.target.slot);
                } else {
                    let field = self.field(f,pc,k);
                    if field==self.leaves.len() { return false; }
                    plan.loads.push(Access.new(pc,k,field));
                }
                j += 1;
            }
            i += 1;
        }
        return plan.loads.len()!=0;
    }

    fn snapshot(var self, f: Builder, g: Graph, at: usize, slot: usize, graphs: Array<Builder>, summary: Summary): bool {
        var segment: Array<usize> = [];
        var next = at;
        while segment.len()<128 && f.blocks[next].kind>=5 {
            next = f.blocks[next].next;
            if contains(segment,next) { break; }
            segment.push(next);
        }
        var todo: Array<usize> = [slot];
        var mask: u64 = 0;
        var i: usize = 0;
        while i<todo.len() {
            let k = todo[i]+0;
            let mode = f.locals[k].flags & 3;
            if mode>1 { return false; }
            var j = g.uses.starts[k]+0;
            while j<g.uses.starts[k+1] {
                let pc = g.uses.targets[j];
                let b = f.blocks[pc];
                if !contains(segment,pc) || b.kind!=7 || b.target.children.len()!=0 { return false; }
                // A by-value copy retains the original aggregate ABI. Rebuild
                // the observed leaves and leave the other fields zeroed.
                let copy = b.op==2 && direct(b.args[0],k) && mode==1 && (f.locals[b.target.slot].flags & 3)==0 &&
                    f.locals[k].ty.equals(f.locals[b.target.slot].ty);
                if copy || (b.op==4 && direct(b.args[0],k)) || (b.op==1 && b.args[0].kind==1 && b.args[0].slot==k) {
                    if g.defs[b.target.slot]!=pc || contains(todo,b.target.slot) { return false; }
                    todo.push(b.target.slot);
                } else if b.op==8 && b.slot+1<summary.base.len() && graphs[b.slot].result_access==0 {
                    var found = false;
                    var arg: usize = 0;
                    while arg<b.args.len() {
                        let a = b.args[arg];
                        if (a.kind==1 || a.kind==2) && a.slot==k {
                            if found || summary.base[b.slot]+arg>=summary.base[b.slot+1] { return false; }
                            if mode==0 && a.kind==1 {
                                let callee = graphs[b.slot];
                                if arg>=callee.parameters.len() || (callee.locals[callee.parameters[arg]].flags & 3)!=0 { return false; }
                                var by_value = Reader.new(pc,slot,arg,b.slot);
                                if !self.reader(callee,by_value) { return false; }
                                var j2: usize = 0;
                                while j2<by_value.loads.len() {
                                    mask = mask | bit(by_value.loads[j2].field);
                                    j2 += 1;
                                }
                                found = true;
                                arg += 1;
                                continue;
                            }
                            if !direct(a,k) { return false; }
                            let contract = summary.slots[summary.base[b.slot]+arg];
                            if !contract.tracked { return false; }
                            var t: usize = 0;
                            while t<contract.paths.len() {
                                let path = contract.paths[t];
                                let index = self.find(path.fields);
                                if path.kind!=1 || index>=self.leaves.len() { return false; }
                                mask = mask | bit(index);
                                t += 1;
                            }
                            var reader = Reader.new(pc,slot,arg,b.slot);
                            if self.readers.len()<4 && self.reader(graphs[b.slot],reader) {
                                self.cost += graphs[b.slot].blocks.len();
                                self.readers.push(reader);
                            }
                            found = true;
                        }
                        arg += 1;
                    }
                    if !found { return false; }
                } else {
                    let field = self.field(f,pc,k);
                    if field>=self.leaves.len() { return false; }
                    mask = mask | bit(field);
                }
                j += 1;
            }
            i += 1;
        }
        self.mask = self.mask | mask;
        self.snapshots.push(Snapshot.new(slot,mask));
        return true;
    }

    // Only the captured scalar address may outlive the projection.
    // The address cannot escape or be stored through twice.
    fn assignment(self, f: Builder, g: Graph, k: usize): usize {
        var end = g.n+0;
        var j = g.uses.starts[k]+0;
        while j<g.uses.starts[k+1] {
            let pc = g.uses.targets[j];
            let b = f.blocks[pc];
            j += 1;
            if b.kind==6 && direct(b.target,k) { continue; }
            if b.kind!=7 { return g.n; }
            if b.op==2 && direct(b.args[0],k) && b.target.children.len()==0 { continue; }
            if end!=g.n || !direct(b.target,k) || (b.op!=1 && b.op!=2 && b.op!=5 && b.op!=6 && b.op!=7) { return g.n; }
            end = pc;
        }
        return end;
    }

    fn helper(self, f: Builder, pc: usize, k: usize, graphs: Array<Builder>, summary: Summary): usize {
        let b = f.blocks[pc];
        let to = b.slot;
        let n = b.args.len();
        if b.op!=8 || to+1>=summary.base.len() { return n; }
        let target = graphs[to];
        if target.result_access!=0 || target.parameters.len()!=n ||
           (integer(target.result)>=12 && !target.result.equals(String.new("()")) && !target.result.equals(String.new("bool"))) { return n; }
        var arg = n;
        var pos: usize = 0;
        while pos<n {
            let a = b.args[pos];
            let p = target.locals[target.parameters[pos]];
            if direct(a,k) && (p.flags & 3)==2 && p.ty.equals(f.locals[k].ty) && arg==n {
                arg = pos+0;
            } else if (a.kind!=1 && a.kind!=3) || (p.flags & 3)!=0 ||
                      (integer(p.ty)>=12 && !p.ty.equals(String.new("bool"))) { return n; }
            pos += 1;
        }
        if arg==n || summary.base[to]+arg>=summary.base[to+1] || !summary.slots[summary.base[to]+arg].tracked { return n; }
        return arg;
    }

    // Reconstruct leaf accesses from the actual helper bodies. Require
    // agreement with the independently inferred COLI path summary.
    fn check_helpers(self, graphs: Array<Builder>, summary: Summary, target: usize, arg: usize, touched: u64, written: u64): bool {
        var work: Array<usize> = [target];
        var args: Array<usize> = [arg];
        var seen: Array<usize> = [];
        var read: u64 = 0;
        var write: u64 = 0;
        var fuel: usize = 1024;
        var i: usize = 0;
        while i<work.len() {
            let id = work[i];
            let pos = args[i];
            i += 1;
            let key = summary.base[id]+pos;
            if contains(seen,key) { continue; }
            seen.push(key);
            let f = graphs[id];
            if f.blocks.len()>fuel { return false; }
            fuel -= f.blocks.len();
            let g = Graph.new(f);
            let param = f.parameters[pos];
            var aliases: Array<usize> = [param];
            if g.defs[param]!=g.n { return false; }
            var j: usize = 0;
            while j<aliases.len() {
                let k = aliases[j]+0;
                j += 1;
                var u = g.uses.starts[k]+0;
                while u<g.uses.starts[k+1] {
                    let pc = g.uses.targets[u];
                    u += 1;
                    let b = f.blocks[pc];
                    if b.kind!=7 || b.target.children.len()!=0 { return false; }
                    let dst = b.target.slot;
                    if b.op==4 && direct(b.args[0],k) && g.defs[dst]==pc &&
                       f.locals[dst].ty.equals(f.locals[k].ty) && !contains(aliases,dst) {
                        aliases.push(dst);
                    } else if b.op==2 || b.op==12 {
                        let leaf = self.projection(f,pc,k);
                        if leaf==self.leaves.len() { return false; }
                        read = read | bit(leaf);
                        if b.op==12 {
                            if self.assignment(f,g,dst)==g.n { return false; }
                            write = write | bit(leaf);
                        }
                    } else if b.op==8 {
                        let next = self.helper(f,pc,k,graphs,summary);
                        if next==b.args.len() { return false; }
                        work.push(b.slot);
                        args.push(next);
                    } else { return false; }
                }
            }
        }
        return touched==read && written==write;
    }

    // Keep a single snapshot for a short exclusive loan. Each accepted
    // helper commits its own writes, including on its fault edge. Stop at
    // joins, backedges and any competing access to the original vector.
    fn mutation(var self, f: Builder, g: Graph, at: usize, slot: usize, graphs: Array<Builder>, summary: Summary,
                sites: Array<Site>): bool {
        if g.defs[slot]!=at || (f.locals[slot].flags & 3)!=2 { return false; }
        var segment: Array<usize> = [];
        var todo: Array<usize> = [f.blocks[at].next];
        var i: usize = 0;
        while i<todo.len() && i<128 {
            let pc = todo[i]+0;
            i += 1;
            if pc==at || pc==f.entry || g.prev.starts[pc]+1!=g.prev.starts[pc+1] { continue; }
            var j: usize = 0;
            while j<sites.len() && sites[j].loan!=pc && sites[j].call!=pc { j += 1; }
            if j<sites.len() { continue; }
            segment.push(pc);
            let block = f.blocks[pc];
            if block.kind>=3 { todo.push(block.next); }
            if block.kind==4 { todo.push(block.other); }
        }
        var aliases: Array<usize> = [slot];
        var mask: u64 = 0;
        let first = self.writes.len();
        i = 0;
        while i<aliases.len() {
            if aliases.len()>16 { return false; }
            let k = aliases[i]+0;
            i += 1;
            var u = g.uses.starts[k]+0;
            while u<g.uses.starts[k+1] {
                let pc = g.uses.targets[u];
                u += 1;
                if !contains(segment,pc) { return false; }
                let b = f.blocks[pc];
                if b.kind!=7 || b.target.children.len()!=0 { return false; }
                let dst = b.target.slot;
                if b.op==4 && direct(b.args[0],k) && g.defs[dst]==pc && (f.locals[dst].flags & 3)==2 &&
                   f.locals[dst].ty.equals(f.locals[k].ty) && !contains(aliases,dst) {
                    aliases.push(dst);
                    continue;
                }
                var end = pc;
                var touched: u64 = 0;
                var written: u64 = 0;
                if b.op==12 {
                    // Scalar addresses keep the original single-use proof.
                    if g.single(k)!=pc || self.writes.len()!=first || i!=aliases.len() { return false; }
                    let leaf = self.projection(f,pc,k);
                    if leaf==self.leaves.len() { return false; }
                    end = self.assignment(f,g,dst);
                    if !contains(segment,end) { return false; }
                    touched = bit(leaf);
                    written = bit(leaf);
                } else if b.op==8 {
                    let arg = self.helper(f,pc,k,graphs,summary);
                    if arg==b.args.len() { return false; }
                    let s = summary.slots[summary.base[b.slot]+arg];
                    var j: usize = 0;
                    while j<s.paths.len() {
                        let path = s.paths[j];
                        let field = self.find(path.fields);
                        if field>=self.leaves.len() || (path.kind!=1 && path.kind!=2) { return false; }
                        touched = touched | bit(field);
                        if path.kind==2 { written = written | bit(field); }
                        j += 1;
                    }
                    if written==0 || !self.check_helpers(graphs,summary,b.slot,arg,touched,written) { return false; }
                } else { return false; }
                if self.writes.len()-first>=8 { return false; }
                var j: usize = 0;
                while j<self.writes.len() {
                    if self.writes[j].pc==end { return false; }
                    j += 1;
                }
                mask = mask | touched;
                self.writes.push(Access.new(end,slot,written as usize));
            }
        }
        if mask==0 { return false; }
        self.mask = self.mask | mask;
        self.snapshots.push(Snapshot.new(slot,mask));
        return true;
    }

    pub fn observe(var self, f: Builder, g: Graph, sites: Array<Site>, graphs: Array<Builder>, summary: Summary): bool {
        var i: usize = 0;
        while i<sites.len() {
            let s = sites[i];
            i += 1;
            if s.arg!=0 { return false; }
            if s.kind==3 { continue; }
            let slot = f.blocks[s.call].target.slot;
            if s.kind==5 {
                if g.defs[slot]!=s.call || (f.locals[slot].flags & 3)!=1 { return false; }
                var j = g.uses.starts[slot]+0;
                while j<g.uses.starts[slot+1] && self.field(f,g.uses.targets[j],slot)!=self.leaves.len() { j += 1; }
                if j<g.uses.starts[slot+1] {
                    if !self.snapshot(f,g,s.call,slot,graphs,summary) { return false; }
                } else {
                    j = g.uses.starts[slot]+0;
                    while j<g.uses.starts[slot+1] {
                        let pc = g.uses.targets[j];
                        let field = self.field(f,pc,slot);
                        self.mask = self.mask | bit(field);
                        self.loads.push(Access.new(pc,slot,field));
                        j += 1;
                    }
                }
            } else if s.kind==6 {
                if !self.mutation(f,g,s.call,slot,graphs,summary,sites) { return false; }
            } else if s.kind!=1 && s.kind!=4 { return false; }
            self.calls.push(Access.new(s.call,s.target,s.kind as usize));
        }
        self.cost += self.calls.len()+self.loads.len()+4*self.snapshots.len()+4*self.writes.len();
        return true;
    }

    pub fn explain(self, var out: String, functions: Array<Node>) {
        let name = functions[self.owner].name;
        var readonly = self.snapshots.len();
        var n: usize = 0;
        while n<self.snapshots.len() {
            var j: usize = 0;
            while j<self.writes.len() && self.writes[j].slot!=self.snapshots[n].slot { j += 1; }
            if j<self.writes.len() { readonly -= 1; }
            n += 1;
        }
        out.append_string(fmt5("PURO ~ local ~: field mask 0x~, stride ~ bytes, ~ readonly row snapshots\n",name,number(self.root),hex(self.mask),number(self.width),number(readonly)));
        var i: usize = 0;
        while i<self.writes.len() {
            out.append_string(fmt2("PURO ~: write back field mask 0x~\n",name,hex(self.writes[i].field as u64)));
            i += 1;
        }
        i = 0;
        while i<self.readers.len() {
            let target = functions[self.readers[i].target].name;
            out.append_string(fmt3("PURO ~ local ~: direct packed reader ~\n",name,number(self.root),target));
            i += 1;
        }
    }

    pub fn suffix(self): String {
        if (self.mask & (self.mask-1))!=0 {
            var text = String.new(".subset");
            text.append_string(hex(self.mask));
            return text;
        }
        var i: usize = 0;
        while bit(i)!=self.mask { i += 1; }
        return id(".column",i);
    }
}

// Rebuild all observations after ABI lowering. A call number alone cannot
// certify a packed load if an argument, a field or its offset has changed.
fn same_access(a: Array<Access>, b: Array<Access>): bool {
    if a.len()!=b.len() { return false; }
    var i: usize = 0;
    while i<a.len() {
        if a[i].pc!=b[i].pc || a[i].slot!=b[i].slot || a[i].field!=b[i].field { return false; }
        i += 1;
    }
    return true;
}

pub fn same(a: Column, b: Column): bool {
    if a.owner!=b.owner || a.root!=b.root || a.mask!=b.mask || a.width!=b.width || a.bytes!=b.bytes ||
       !same_access(a.writes,b.writes) || !same_access(a.calls,b.calls) || !same_access(a.loads,b.loads) || a.leaves.len()!=b.leaves.len() ||
       a.snapshots.len()!=b.snapshots.len() || a.readers.len()!=b.readers.len() { return false; }
    var i: usize = 0;
    while i<a.leaves.len() {
        if a.leaves[i].width!=b.leaves[i].width || !a.leaves[i].indices().equals(b.leaves[i].indices()) { return false; }
        i += 1;
    }
    i = 0;
    while i<a.snapshots.len() {
        if a.snapshots[i].slot!=b.snapshots[i].slot || a.snapshots[i].mask!=b.snapshots[i].mask { return false; }
        i += 1;
    }
    i = 0;
    while i<a.readers.len() {
        let x = a.readers[i];
        let y = b.readers[i];
        if x.pc!=y.pc || x.slot!=y.slot || x.arg!=y.arg || x.target!=y.target || !same_access(x.loads,y.loads) { return false; }
        i += 1;
    }
    return true;
}
