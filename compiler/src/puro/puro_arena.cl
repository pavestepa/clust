use crate.ir_format.{fmt6};
// An arena may reuse bytes across owners only after the last possible
// observation of the previous payload, including loans and unwind paths.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.puro_graph.{Graph,Site};
use crate.puro_columns.bit;
use crate.ir_text.number;
use crate.ir_module.Module;
use crate.provenance.contains;

pub class Slot {
    pub root: usize;
    pub def: usize;
    pub push: usize;
    pub capacity: usize;
    pub offset: usize;
    pub bytes: usize;
    pub live: Array<bool>;
    pub loans: Array<usize>;
    new(root: usize, def: usize, push: usize, capacity: usize, bytes: usize) {
        self.root = root;
        self.def = def;
        self.push = push;
        self.capacity = capacity;
        self.offset = 0;
        self.bytes = bytes;
        let live: Array<bool> = [];
        let loans: Array<usize> = [];
        self.live = live;
        self.loans = loans;
    }
}

pub class Pool {
    pub owner: usize;
    pub stack: bool;
    pub bytes: usize;
    pub score: usize;
    pub peak: usize;
    pub total: usize;
    pub slots: Array<Slot>;
    new(owner: usize) {
        self.owner = owner;
        self.stack = false;
        self.bytes = 0;
        self.score = 0;
        self.peak = 0;
        self.total = 0;
        let slots: Array<Slot> = [];
        self.slots = slots;
    }
}

fn reach(f: Builder, g: Graph, var todo: Array<usize>, forward: bool): Array<bool> {
    var seen: Array<bool> = [];
    while seen.len()<g.n { seen.push(false); }
    var i: usize = 0;
    while i<todo.len() {
        let pc = todo[i]+0;
        i += 1;
        if seen[pc] { continue; }
        seen[pc] = true;
        if forward {
            let b = f.blocks[pc];
            if b.kind>=3 { todo.push(b.next); }
            if b.kind==4 || b.kind>=6 { todo.push(b.other); }
        } else {
            var j = g.prev.starts[pc]+0;
            while j<g.prev.starts[pc+1] { todo.push(g.prev.targets[j]); j += 1; }
        }
    }
    return seen;
}

fn member(m: Module, index: usize, f: Builder, g: Graph, def: usize, root: usize, sites: Array<Site>, var owners: Array<Slot>, loops: Array<crate.puro_ranges.Cycle>) {
    var push = g.n+0;
    var uses: Array<usize> = [];
    var loans: Array<usize> = [];
    var i: usize = 0;
    while i<sites.len() {
        let s = sites[i];
        i += 1;
        if s.kind==1 {
            if push!=g.n { return; }
            push = s.call;
        }
        if s.kind==6 {
            let col = crate.ir_columns.lookup(m,index,s.call,false);
            if col>=m.columns.len() { return; }
            let slot = f.blocks[s.call].target.slot;
            let c = m.columns[col];
            var j: usize = 0;
            let before = uses.len();
            while j<c.writes.len() {
                if c.writes[j].slot==slot { uses.push(c.writes[j].pc); }
                j += 1;
            }
            if uses.len()==before { return; }
        }
        if crate.ir_regions.lookup(m,index,s.loan)<m.accesses.len() { return; }
        loans.push(s.loan);
        uses.push(s.loan);
        uses.push(s.call);
        if s.kind==5 {
            let k = f.blocks[s.call].target.slot;
            var j = g.uses.starts[k]+0;
            while j<g.uses.starts[k+1] { uses.push(g.uses.targets[j]); j += 1; }
            let col = crate.ir_columns.lookup(m,index,s.call,false);
            if col<m.columns.len() {
                let c = m.columns[col];
                j = 0;
                while j<c.readers.len() {
                    if c.readers[j].slot==k { uses.push(c.readers[j].pc); }
                    j += 1;
                }
            }
        }
    }
    if push==g.n { return; }
    let col = crate.ir_columns.lookup(m,index,push,false);
    var capacity: usize = 0;
    var width: usize = 0;
    if col<m.columns.len() {
        capacity = m.columns[col].count;
        width = m.columns[col].width;
    } else {
        let a = crate.ir_regions.lookup(m,index,push);
        if a==m.accesses.len() || m.accesses[a].kind!=4 { return; }
        let key = crate.ir_collections.element_key(f.locals[root].ty);
        if crate.hir.integer(key)>=12 { return; }
        capacity = m.accesses[a].root;
        width = crate.ir_types.width(key)/8;
    }
    if capacity==0 || capacity>67108864/width || crate.puro_ranges.cardinality(f,def,push,g.prev,loops)!=capacity { return; }
    var start: Array<usize> = [push];
    var live = reach(f,g,start,true);
    let needed = reach(f,g,uses,false);
    i = 0;
    while i<g.n { if !needed[i] { live[i] = false; } i += 1; }
    var slot = Slot.new(root,def,push,capacity,capacity*width);
    slot.loans = loans;
    slot.live = live;
    owners.push(slot);
}

fn order(owners: Array<Slot>, push: bool): Array<usize> {
    var ids: Array<usize> = [];
    var i: usize = 0;
    while i<owners.len() {
        var j = i+0;
        ids.push(i);
        while j>0 {
            let prev = ids[j-1]+0;
            if push && owners[prev].push<=owners[i].push || !push && owners[prev].bytes>=owners[i].bytes { break; }
            ids[j] = prev;
            j -= 1;
        }
        ids[j] = i;
        i += 1;
    }
    return ids;
}

fn overlap(a: Slot, b: Slot): bool {
    var i: usize = 0;
    while i<a.live.len() {
        if a.live[i] && b.live[i] { return true; }
        i += 1;
    }
    return false;
}

fn pack(owners: Array<Slot>, sorted: Array<usize>, edges: Array<u64>, mask: u64, align: usize, var offsets: Array<usize>): usize {
    var high: usize = 0;
    var i: usize = 0;
    while i<sorted.len() {
        let k = sorted[i];
        if (mask & bit(k))!=0 {
            var offset: usize = 0;
            var j: usize = 0;
            while j<i {
                let p = sorted[j];
                j += 1;
                if (edges[k] & bit(p) & mask)==0 { continue; }
                let end = offsets[p]+owners[p].bytes;
                if end>offset && offsets[p]<offset+owners[k].bytes {
                    offset = ((end+align-1)/align)*align;
                    j = 0;
                }
            }
            offsets[k] = offset;
            let end = offset+owners[k].bytes;
            if end>67108864 { return 0; }
            if end>high { high = end; }
        }
        i += 1;
    }
    return high;
}

pub fn choose(owners: Array<Slot>, budget: usize, var pool: Pool) {
    if owners.len()==0 || owners.len()>16 { return; }
    let sorted = order(owners,false);
    let calls = order(owners,true);
    var edges: Array<u64> = [];
    var offsets: Array<usize> = [];
    var best: Array<usize> = [];
    var selected: u64 = 0;
    var conflicts: usize = 0;
    var i: usize = 0;
    while i<owners.len() {
        var mask: u64 = 0;
        var j: usize = 0;
        while j<owners.len() {
            if j<i && overlap(owners[i],owners[j]) {
                mask = mask | bit(j);
                let reverse = edges[j] | bit(i);
                edges[j] = reverse;
                conflicts += 1;
            }
            j += 1;
        }
        edges.push(mask);
        offsets.push(0);
        i += 1;
    }
    // A dense twelve-owner group has 66 conflict pairs. Keep that
    // search bound for denser inputs, but admit sparse overlaps up to
    // sixteen owners. The byte-range check below still covers every pair.
    let limit = if conflicts>66 {12 as usize} else {owners.len()};
    var round: usize = 0;
    while round<2 {
        var mask: u64 = 0;
        var total: usize = 0;
        var peak: usize = 0;
        var demand: Array<usize> = [];
        while demand.len()<owners[0].live.len() { demand.push(0); }
        i = 0;
        while i<limit {
            let k = if round==0 {sorted[i]} else {calls[i]};
            i += 1;
            mask = mask | bit(k);
            total += owners[k].bytes;
            var j: usize = 0;
            while j<demand.len() {
                if owners[k].live[j] {
                    let bytes = demand[j]+owners[k].bytes;
                    demand[j] = bytes;
                    if bytes>peak { peak = bytes; }
                }
                j += 1;
            }
            var align: usize = 16;
            while align<=64 {
                let high = pack(owners,sorted,edges,mask,align,offsets);
                align *= 4;
                if high==0 || high>peak+(i-1)*16 { continue; }
                let stack = high<=budget;
                let requests = if stack {i} else {i-1};
                if requests==0 { continue; }
                var cost = i*3+(if stack {(high+255)/256} else {8});
                j = 0;
                while j<owners.len() {
                    if (mask & bit(j))!=0 && offsets[j]%64!=0 { cost += 2; }
                    j += 1;
                }
                let saved: usize = if total>high {(total-high+63)/64} else {0};
                let benefit = requests*32+(if saved<512 {saved} else {512});
                if benefit<=cost+pool.score { continue; }
                pool.bytes = high;
                pool.stack = stack;
                pool.peak = peak;
                pool.total = total;
                pool.score = benefit-cost;
                best = offsets.copy();
                selected = mask;
            }
        }
        round += 1;
    }
    i = 0;
    while i<calls.len() {
        let k = calls[i];
        i += 1;
        if (selected & bit(k))==0 { continue; }
        let a = owners[k];
        var j: usize = 0;
        while j<owners.len() {
            if (edges[k] & bit(j) & selected)!=0 && best[k]<best[j]+owners[j].bytes && best[j]<best[k]+a.bytes {
                pool.score = 0;
                return;
            }
            j += 1;
        }
        var slot = Slot.new(a.root,a.def,a.push,a.capacity,a.bytes);
        slot.loans = a.loans.copy();
        slot.offset = best[k];
        pool.slots.push(slot);
    }
}

pub fn select(var m: Module, functions: Array<Node>, graphs: Array<Builder>) {
    var i: usize = 0;
    while i<graphs.len() {
        let index = i+0;
        i += 1;
        var j: usize = 0;
        var enabled = false;
        var budget: usize = 2048;
        let f = graphs[index];
        while j<m.regions.len() {
            let p = m.regions[j];
            if p.id==index {
                if p.kind==2 || (p.kind==6 && p.count>0) { enabled = true; }
                if p.kind==3 {
                    let key = crate.ir_collections.element_key(f.locals[p.root].ty);
                    let size = p.count*crate.ir_types.width(key)/8;
                    budget = if budget>size {budget-size} else {0};
                }
            }
            j += 1;
        }
        if !enabled { continue; }
        let g = Graph.new(f);
        let loops = crate.puro_ranges.production(f);
        var owners: Array<Slot> = [];
        j = 0;
        while j<g.n && owners.len()<16 {
            if f.blocks[j].kind==7 && f.blocks[j].op==14 && crate.ir_types.vector(f.locals[f.blocks[j].target.slot].ty) {
                let def = g.fresh(f,functions,j);
                if def<g.n {
                    let root = f.blocks[def].target.slot;
                    var sites: Array<Site> = [];
                    if g.sites(f,functions,root,sites) { member(m,index,f,g,def,root,sites,owners,loops); }
                }
            }
            j += 1;
        }
        var pool = Pool.new(index);
        choose(owners,budget,pool);
        if pool.score==0 { continue; }
        j = 0;
        while j<pool.slots.len() {
            let s = pool.slots[j];
            var k: usize = 0;
            while k<s.loans.len() {
                m.accesses.push(crate.puro_regions.Use.new(index,s.loans[k],s.root,1));
                k += 1;
            }
            j += 1;
        }
        if m.explain {
            let name = functions[index].name;
            let kind = if pool.stack {String.new("stack")} else {String.new("heap")};
            m.explanation.append_string(fmt6("PURO ~: ~ arena, ~ owners, ~ bytes, ~ separate, ~ live, score=",name,kind,number(pool.slots.len()),number(pool.bytes),number(pool.total),number(pool.peak)));
            m.explanation.append_string(number(pool.score));
            m.explanation.append("\n");
        }
        m.pools.push(pool);
    }
}
