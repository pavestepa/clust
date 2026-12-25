use crate.ir_format.{fmt2,fmt3,fmt5};
// Layout offers for a private vector share a budget. A certificate names
// its exact definition and operations. Recheck it after physical lowering.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.hir.Node;
use crate.puro_graph.{Graph,Site};
use crate.ir_text.number;
use crate.ir_module.Module;
use crate.puro_search.{Candidate,choose,selected};
use crate.provenance.contains;

pub class Region {
    pub id: usize;
    pub alloc: usize;
    pub def: usize;
    pub root: usize;
    pub kind: u8;
    pub call: usize;
    pub count: usize;
    new(id: usize, alloc: usize, def: usize, root: usize, kind: u8, call: usize, count: usize) {
        self.id = id;
        self.alloc = alloc;
        self.def = def;
        self.root = root;
        self.kind = kind;
        self.call = call;
        self.count = count;
    }
}

fn last_copy(f: Builder, root: usize, after: usize, observed: Array<bool>, effects: Array<bool>): bool {
    var seen: Array<bool> = [];
    while seen.len()<f.blocks.len() { seen.push(false); }
    var todo: Array<usize> = [after];
    var wait = false;
    var i: usize = 0;
    while i<todo.len() {
        let pc = todo[i]+0;
        i += 1;
        if seen[pc] { continue; }
        seen[pc] = true;
        if observed[pc] { return false; }
        let b = f.blocks[pc];
        if b.kind==5 && contains(b.ends,root) { continue; }
        if b.kind==7 && (crate.flow.waits(b) || (b.op==8 && effects[b.slot])) { wait = true; }
        if b.kind>=3 { todo.push(b.next); }
        if b.kind==4 || b.kind>=6 { todo.push(b.other); }
    }
    return wait;
}

fn release(f: Builder, root: usize, sites: Array<Site>, effects: Array<bool>, bytes: Array<u8>): usize {
    var copies: Array<usize> = [];
    var i: usize = 0;
    while i<sites.len() {
        let s = sites[i];
        let op = bytes[s.target];
        if op==6 && s.arg==1 { copies.push(s.call); }
        if op==0 && (s.kind==0 || s.kind==5 || s.kind==6) { return f.blocks.len(); }
        i += 1;
    }
    if copies.len()==0 { return f.blocks.len(); }
    // Index every observation, including earlier copies reached on a back
    // edge. Bound the number of proofs attempted, not the number of uses.
    var observed: Array<bool> = [];
    while observed.len()<f.blocks.len() { observed.push(false); }
    i = 0;
    while i<sites.len() {
        observed[sites[i].loan] = true;
        observed[sites[i].call] = true;
        i += 1;
    }
    i = copies.len();
    var fuel: usize = 8;
    while i>0 && fuel>0 {
        fuel -= 1;
        i -= 1;
        let pc = copies[i];
        if last_copy(f,root,f.blocks[pc].next,observed,effects) { return pc; }
    }
    return f.blocks.len();
}

pub fn exact(f: Builder, g: Graph, sites: Array<Site>, plain: bool): usize {
    var push = f.blocks.len();
    var i: usize = 0;
    while i<sites.len() {
        let s = sites[i];
        if s.arg!=0 { return f.blocks.len(); }
        if s.kind==1 && push==f.blocks.len() { push = s.call; }
        else if s.kind==5 {
            if plain && !g.copied(f,s.call,true) { return f.blocks.len(); }
        } else if s.kind!=3 && s.kind!=4 && !(s.kind==6 && !plain) { return f.blocks.len(); }
        i += 1;
    }
    return push;
}

pub fn saving(count: usize): usize {
    var extra = (count-1)/4;
    var benefit: usize = 0;
    while extra!=0 && benefit<16 { extra /= 2; benefit += 1; }
    return benefit;
}

fn offer(var choices: Array<Candidate>, var plans: Array<Region>, group: usize, plan: Region, cost: usize, benefit: usize) {
    if plans.len()>=512 { return; }
    choices.push(Candidate.new(group,cost,benefit));
    plans.push(plan);
}

fn collect(var m: Module, index: usize, functions: Array<Node>, graphs: Array<Builder>, f: Builder, effects: Array<bool>,
           folds: Array<crate.puro_scan.Fold>, views: Array<bool>, types: crate.nominals.Registry, summary: crate.puro_fields.Summary,
           var choices: Array<Candidate>, var plans: Array<Region>) {
    if f.blocks.len()>2048 || plans.len()>=512 { return; }
    var i: usize = 0;
    while i<f.blocks.len() && (f.blocks[i].op!=14 || f.blocks[i].kind!=7) { i += 1; }
    if i==f.blocks.len() { return; }
    let g = Graph.new(f);
    let loops = crate.puro_ranges.production(f);
    while i<f.blocks.len() && plans.len()<512 {
        let alloc = i+0;
        let b = f.blocks[i];
        i += 1;
        if b.kind!=7 || b.op!=14 { continue; }
        let key = f.locals[b.target.slot].ty;
        if !crate.ir_types.vector(key) { continue; }
        let element = crate.ir_collections.element_key(key);
        let scalar = crate.hir.integer(element)<12;
        var width = crate.puro_stream.width(element,types);
        let empty: Array<usize> = [];
        var column = crate.puro_columns.Column.new(index,0);
        let aggregate = !scalar && column.shape(element,empty,m,types) && column.leaves.len()>1;
        if aggregate { width = column.bytes; }
        if width==0 { continue; }
        let def = g.fresh(f,functions,alloc);
        if def==g.n { continue; }
        let root = f.blocks[def].target.slot;
        var sites: Array<Site> = [];
        if !g.sites(f,functions,root,sites) {
            if m.explain {
                let name = functions[index].name;
                m.explanation.append_string(fmt2("PURO ~ local ~: owned (escaping or ambiguous use)\n",name,number(root)));
            }
            continue;
        }
        let group = plans.len();
        if effects[index] {
            if element.equals(String.new("u8")) {
                let call = release(f,root,sites,effects,m.bytes);
                if call<g.n { offer(choices,plans,group,Region.new(index,alloc,def,root,1,call,0),1,32); }
            }
            continue;
        }
        var stream = crate.puro_stream.Stream.new(m.checked);
        if (scalar || crate.puro_stream.width(element,types)!=0) && stream.propose(f,graphs,sites,folds,width,functions,views,g,root,element) {
            let id = m.streams.len();
            offer(choices,plans,group,Region.new(index,alloc,def,root,5,id,0),stream.cost,stream.benefit);
            m.streams.push(stream);
        }
        let producer = exact(f,g,sites,false);
        if aggregate && producer<g.n && column.observe(f,g,sites,graphs,summary) {
            let mask = column.mask+0;
            if column.pack(mask) {
                column.root = root;
                var count = crate.puro_ranges.cardinality(f,def,producer,g.prev,loops);
                var cost = 8+column.cost+column.snapshots.len()*((width+7)/8);
                var benefit = (width-column.width)*(column.calls.len()+column.loads.len());
                if count>4 && count<=67108864/column.width { benefit += saving(count); cost += 1; }
                else { count = 0; }
                column.count = count;
                offer(choices,plans,group,Region.new(index,alloc,def,root,6,m.columns.len(),count),cost,benefit);
                m.columns.push(column);
            }
        }
        let push = exact(f,g,sites,true);
        var count: usize = 0;
        if push<g.n {
            count = crate.puro_ranges.cardinality(f,def,push,g.prev,loops);
            if count>4 && count<=67108864/width {
                offer(choices,plans,group,Region.new(index,alloc,def,root,2,push,count),4,saving(count));
            }
        }
        if element.equals(String.new("u8")) {
            if (crate.puro_trials.flags() & 16)!=0 {
                let n = crate.puro_trials.scratch(f,functions,g,def,sites,m.bytes);
                if n!=0 { offer(choices,plans,group,Region.new(index,alloc,def,root,7,0,n),4+(n+15)/16,16+n); }
            }
            let append = crate.puro_views.view(f,g,def,sites,m.readers,m.bytes);
            if append<g.n { offer(choices,plans,group,Region.new(index,alloc,def,root,4,append,0),12,32+sites.len()); }
        }
        if crate.hir.integer(element)>=12 { continue; }
        let bounded = g.bounded(f,def,sites,width,loops,count);
        if bounded!=0 {
            offer(choices,plans,group,Region.new(index,alloc,def,root,3,0,bounded),4+(bounded*width+7)/8,16+bounded);
        }
    }
}

// A u128 selection mask cannot represent later offers. Keep the compact
// solver for small modules. For larger sets, record one choice per owner
// and capacity, then reconstruct a single solution under the same budget.
fn large(choices: Array<Candidate>, plans: Array<Region>, limit: usize): Array<bool> {
    // All feasible costs are multiples of this unit. Collapsing equal
    // columns preserves both the optimal score and the original tie order.
    var unit = limit;
    var costs: Array<usize> = [];
    var k: usize = 0;
    while k<choices.len() && unit>1 {
        var n = choices[k].cost+0;
        while n!=0 {
            let r = unit%n;
            unit = n;
            n = r;
        }
        k += 1;
    }
    let budget = limit/unit;
    var score: Array<usize> = [];
    var take: Array<usize> = [];
    var result: Array<bool> = [];
    while score.len()<=budget { score.push(0); }
    // Estimate the gap to the next geometric capacity once per exact
    // reservation. Scale the gap using the same capped log as growth.
    var gains: Array<usize> = [];
    var index: usize = 0;
    while index<choices.len() {
        var gain = choices[index].benefit+0;
        if plans[index].kind==2 {
            let count = plans[index].count;
            var capacity: usize = 4;
            while capacity<count { capacity *= 2; }
            if capacity>count { gain += saving(capacity-count); }
        }
        gains.push(gain);
        costs.push(choices[index].cost/unit);
        index += 1;
    }
    var start: usize = 0;
    while start<choices.len() {
        var end = start+1;
        while end<choices.len() && choices[end].owner==choices[start].owner { end += 1; }
        while result.len()<end { result.push(false); }
        var cap = budget+1;
        while cap>0 {
            cap -= 1;
            var best = score[cap]+0;
            var picked = choices.len();
            var j = start+0;
            while j<end {
                let price = costs[j];
                if cap>=price {
                    let value = score[cap-price]+gains[j];
                    if value>best { best = value; picked = j+0; }
                }
                j += 1;
            }
            score[cap] = best;
            take.push(picked);
        }
        start = end;
    }
    var cap: usize = 0;
    while score[cap]!=score[budget] { cap += 1; }
    var pos = take.len();
    while pos>0 {
        pos -= budget+1;
        let choice = take[pos+budget-cap];
        if choice<choices.len() {
            result[choice] = true;
            cap -= costs[choice];
        }
    }
    return result;
}

pub fn select(var m: Module, functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>,
              foreign: Array<bool>, views: Array<bool>, types: crate.nominals.Registry, summary: crate.puro_fields.Summary) {
    let folds = crate.puro_scan.summaries(graphs,functions,views,effects,foreign,m.checked);
    var choices: Array<Candidate> = [];
    var plans: Array<Region> = [];
    var i: usize = 0;
    while i<graphs.len() {
        collect(m,i,functions,graphs,graphs[i],effects,folds,views,types,summary,choices,plans);
        i += 1;
    }
    var extended: Array<bool> = [];
    var mask: u128 = 0;
    if choices.len()>128 { extended = large(choices,plans,512); }
    else { mask = choose(choices,512); }
    i = 0;
    while i<plans.len() {
        let p = plans[i];
        let name = functions[p.id].name;
        var action: str = "alternative skipped by search";
        if (extended.len()==0 && selected(mask,i)) || (extended.len()!=0 && extended[i]) {
            if p.kind==1 { action = "release copied source before suspension"; }
            if p.kind==6 {
                let c = m.columns[p.call];
                action = if (c.mask & (c.mask-1))==0 {"single field vector"} else {"compact row vector"};
                if m.explain { c.explain(m.explanation,functions); }
                m.packed.push(p.call);
            }
            if p.kind==2 || (p.kind==6 && p.count!=0) {
                if p.kind==2 { action = "exact initial capacity"; }
                if m.explain {
                    m.explanation.append_string(fmt3("PURO ~ local ~: reserve exactly ~ elements at first push\n",name,number(p.root),number(p.count)));
                }
            }
            if p.kind==5 {
                action = "streaming reduction";
                if m.explain { m.streams[p.call].explain(m.explanation,name,p.root); }
            }
            if p.kind==4 { action = "borrowed byte range"; }
            if p.kind==3 { action = "bounded stack vector"; }
            if p.kind==7 { action = "T5 scoped byte region"; }
            m.regions.push(Region.new(p.id,p.alloc,p.def,p.root,p.kind,p.call,p.count));
        }
        if m.explain {
            let choice = choices[i];
            m.explanation.append_string(fmt5("PURO ~ local ~: ~, cost=~ benefit=~\n",name,number(p.root),String.new(action),number(choice.cost),number(choice.benefit)));
        }
        i += 1;
    }
}

pub fn storage(regions: Array<Region>, index: usize): bool {
    var i: usize = 0;
    while i<regions.len() {
        if regions[i].id==index && regions[i].kind!=1 && regions[i].kind!=5 { return true; }
        i += 1;
    }
    return false;
}

pub fn rewrite(m: Module, index: usize, var f: Builder) {
    let regions = m.regions;
    var i: usize = 0;
    while i<regions.len() {
        let p = regions[i];
        i += 1;
        if p.id!=index { continue; }
        if p.kind==5 { m.streams[p.call].apply(f,p.def,p.root); }
        if p.kind!=1 { continue; }
        let span = crate.loader.site(f.blocks[p.call].span);
        var end = Block.new(span);
        end.kind = 5;
        end.next = f.blocks[p.call].next;
        end.ends.push(p.root);
        let at = f.blocks.len();
        f.blocks[p.call].next = at;
        f.blocks.push(end);
    }
}

pub class Use {
    pub id: usize;
    pub pc: usize;
    pub root: usize;
    pub kind: u8;
    new(id: usize, pc: usize, root: usize, kind: u8) {
        self.id = id;
        self.pc = pc;
        self.root = root;
        self.kind = kind;
    }
}

pub fn validate(var m: Module, functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>,
                types: crate.nominals.Registry, summary: crate.puro_fields.Summary): bool {
    var i: usize = 0;
    while i<m.regions.len() {
        if m.regions[i].kind==1 || m.regions[i].kind==5 { i += 1; continue; }
        let id = m.regions[i].id+0;
        let f = graphs[id];
        let g = Graph.new(f);
        let loops = crate.puro_ranges.production(f);
        while i<m.regions.len() && m.regions[i].id==id {
            let p = m.regions[i];
            i += 1;
            if p.kind==1 || p.kind==5 { continue; }
            if effects[id] || p.def>=f.blocks.len() || p.root>=f.locals.len() || p.alloc>=f.blocks.len() || f.blocks[p.alloc].op!=14 { return false; }
            if g.fresh(f,functions,p.alloc)!=p.def || f.blocks[p.def].target.slot!=p.root { return false; }
            var sites: Array<Site> = [];
            if !g.sites(f,functions,p.root,sites) { return false; }
            if p.kind==6 {
                let push = exact(f,g,sites,false);
                if push==g.n || (p.count!=0 && crate.puro_ranges.cardinality(f,p.def,push,g.prev,loops)!=p.count) { return false; }
                if p.call>=m.columns.len() || m.columns[p.call].count!=p.count { return false; }
                var actual = crate.puro_columns.Column.new(p.id,p.root);
                let empty: Array<usize> = [];
                let key = crate.ir_collections.element_key(f.locals[p.root].ty);
                if !actual.shape(key,empty,m,types) || !actual.observe(f,g,sites,graphs,summary) { return false; }
                let mask = actual.mask+0;
                if !actual.pack(mask) || !crate.puro_columns.same(m.columns[p.call],actual) { return false; }
            } else if p.kind==2 {
                if exact(f,g,sites,true)!=p.call || crate.puro_ranges.cardinality(f,p.def,p.call,g.prev,loops)!=p.count { return false; }
                let target = f.blocks[p.call].slot;
                if !contains(m.sized,target) { m.sized.push(target); }
                m.accesses.push(Use.new(p.id,p.call,p.count,4));
            } else if p.kind==4 {
                if crate.puro_views.view(f,g,p.def,sites,m.readers,m.bytes)!=p.call { return false; }
                m.accesses.push(Use.new(p.id,p.call,p.root,5));
                var j: usize = 0;
                while j<sites.len() {
                    let s = sites[j];
                    if s.call!=p.call { m.accesses.push(Use.new(p.id,s.loan,p.root,1)); }
                    j += 1;
                }
            } else if p.kind==3 || p.kind==7 {
                let element = crate.ir_collections.element_key(f.locals[p.root].ty);
                if p.kind==7 {
                    if !element.equals(String.new("u8")) || p.count==0 ||
                       crate.puro_trials.scratch(f,functions,g,p.def,sites,m.bytes)!=p.count { return false; }
                } else if crate.hir.integer(element)>=12 || g.bounded(f,p.def,sites,crate.ir_types.width(element)/8,loops,0)!=p.count { return false; }
                var j: usize = 0;
                while j<sites.len() {
                    let s = sites[j];
                    m.accesses.push(Use.new(p.id,s.loan,p.root,1));
                    if s.kind==1 || s.kind==2 { m.accesses.push(Use.new(p.id,s.call,p.root,s.kind+1)); }
                    j += 1;
                }
            } else { return false; }
        }
    }
    return true;
}
