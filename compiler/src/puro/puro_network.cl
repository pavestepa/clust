use crate.ir_format.{fmt2,fmt3,fmt5};
// Join an owner with every parameter that can receive its descriptor.
// A missing predecessor, unknown transfer or escape pins the component.
use core.string.String;
use crate.hir.Node;
use crate.flow.Builder;
use crate.puro_graph.{Graph,Site,direct};
use crate.ir_module.Module;
use crate.ir_text.{number,starts};
use crate.nominals.Registry;
use crate.provenance.contains;
use crate.puro_columns.{Column,Access,hex};
use crate.puro_regions.{Region,Use,saving};
use crate.puro_search.{Candidate,choose,selected};

class Vertex {
    pub id: usize;
    pub slot: usize;
    pub def: usize;
    pub methods: Array<Site>;
    pub outgoing: Array<Access>;
    pub edges: Array<usize>;
    pub incoming: usize;
    pub valid: bool;
    new(id: usize, slot: usize, def: usize) {
        self.id = id;
        self.slot = slot;
        self.def = def;
        let methods: Array<Site> = [];
        let outgoing: Array<Access> = [];
        let edges: Array<usize> = [];
        self.methods = methods;
        self.outgoing = outgoing;
        self.edges = edges;
        self.incoming = 0;
        self.valid = true;
    }

    pub fn connect(var self, f: Builder, g: Graph, functions: Array<Node>, graphs: Array<Builder>, views: Array<bool>): bool {
        var todo: Array<usize> = [];
        todo.push(self.slot);
        var i: usize = 0;
        while i<todo.len() {
            if todo.len()>512 { return false; }
            let k = todo[i]+0;
            i += 1;
            let local = f.locals[k];
            if !local.ty.equals(f.locals[self.slot].ty) || (contains(f.parameters,k) && g.defs[k]!=g.n) { return false; }
            let view = (local.flags & 3)!=0;
            var j = g.uses.starts[k]+0;
            while j<g.uses.starts[k+1] {
                let pc = g.uses.targets[j];
                j += 1;
                let b = f.blocks[pc];
                if b.kind!=7 || b.target.children.len()!=0 || b.args.len()==0 { return false; }
                let dst = b.target.slot;
                let a = b.args[0];
                if g.defs[dst]==pc && (((b.op==3 || b.op==4) && whole(a,k,view)) ||
                   (b.op==1 && a.kind==1 && a.slot==k)) {
                    if contains(todo,dst) { return false; }
                    todo.push(dst);
                    continue;
                }
                if b.op!=8 { return false; }
                let target = graphs[b.slot];
                let name = functions[b.slot].name;
                var matched = false;
                var p: usize = 0;
                while p<b.args.len() {
                    let arg = b.args[p];
                    if (arg.kind==1 || arg.kind==2) && arg.slot==k {
                        if !whole(arg,k,view) && !(arg.kind==1 && !view) { return false; }
                        if p>=target.parameters.len() { return false; }
                        let formal = target.parameters[p];
                        if !target.locals[formal].ty.equals(local.ty) { return false; }
                        if starts(name,"$core_vec.") {
                            if p!=0 { return false; }
                            self.methods.push(Site.new(pc,pc,b.slot,p,crate.puro_graph.method(name)));
                        } else {
                            if views[b.slot] || starts(name,"$") || target.result_access!=0 { return false; }
                            self.outgoing.push(Access.new(b.slot,formal,pc));
                        }
                        matched = true;
                    }
                    p += 1;
                }
                if !matched { return false; }
            }
        }
        return true;
    }
}

fn whole(a: Node, k: usize, view: bool): bool {
    return if view {direct(a,k)} else {a.kind==2 && a.slot==k && a.children.len()==0};
}

fn collect(m: Module, functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>, foreign: Array<bool>): Array<Vertex> {
    let indirect = crate.ir_aliases.indirect(graphs);
    var nodes: Array<Vertex> = [];
    var incoming: Array<usize> = [];
    while incoming.len()<graphs.len() { incoming.push(0); }
    var i: usize = 0;
    while i<graphs.len() {
        let f = graphs[i];
        var j: usize = 0;
        var has = false;
        while j<f.blocks.len() {
            let b = f.blocks[j];
            if b.kind==7 && b.op==8 && !m.views[b.slot] {
                let count = incoming[b.slot]+1;
                incoming[b.slot] = count;
            }
            if b.kind==7 && b.op==14 && crate.ir_types.vector(f.locals[b.target.slot].ty) { has = true; }
            j += 1;
        }
        let name = functions[i].name;
        let id = i+0;
        i += 1;
        if starts(name,"$") || effects[id] || foreign[id] || f.blocks.len()>2048 || f.locals.len()>4096 { continue; }
        j = 0;
        while j<f.parameters.len() {
            if crate.ir_types.vector(f.locals[f.parameters[j]].ty) { has = true; }
            j += 1;
        }
        if !has { continue; }
        let g = Graph.new(f);
        j = 0;
        while !indirect[id] && !name.equals(String.new("main")) && j<f.parameters.len() {
            let slot = f.parameters[j];
            if crate.ir_types.vector(f.locals[slot].ty) {
                var node = Vertex.new(id,slot,g.n);
                if node.connect(f,g,functions,graphs,m.views) { nodes.push(node); }
            }
            j += 1;
        }
        j = 0;
        while j<g.n {
            let b = f.blocks[j];
            let alloc = j+0;
            j += 1;
            if b.kind!=7 || b.op!=14 || !crate.ir_types.vector(f.locals[b.target.slot].ty) { continue; }
            let def = g.fresh(f,functions,alloc);
            if def==g.n { continue; }
            var p: usize = 0;
            while p<m.regions.len() && !(m.regions[p].id==id && m.regions[p].def==def) { p += 1; }
            if p<m.regions.len() { continue; }
            var node = Vertex.new(id,f.blocks[def].target.slot,def);
            if node.connect(f,g,functions,graphs,m.views) && node.outgoing.len()!=0 { nodes.push(node); }
        }
    }
    i = 0;
    while i<nodes.len() {
        var j: usize = 0;
        while j<nodes[i].outgoing.len() {
            let id = nodes[i].outgoing[j].pc+0;
            let slot = nodes[i].outgoing[j].slot+0;
            var k: usize = 0;
            while k<nodes.len() && !(nodes[k].id==id && nodes[k].slot==slot) { k += 1; }
            if k==nodes.len() { nodes[i].valid = false; }
            else {
                let count = nodes[k].incoming+1;
                nodes[k].incoming = count;
                var links = nodes[i].edges.copy();
                links.push(k);
                nodes[i].edges = links;
                var back = nodes[k].edges.copy();
                back.push(i);
                nodes[k].edges = back;
            }
            j += 1;
        }
        i += 1;
    }
    i = 0;
    while i<nodes.len() {
        let id = nodes[i].id+0;
        if nodes[i].def==graphs[id].blocks.len() && (nodes[i].incoming==0 || nodes[i].incoming!=incoming[id]) { nodes[i].valid = false; }
        i += 1;
    }
    return nodes;
}

class Component {
    pub owners: usize;
    pub count: usize;
    pub width: usize;
    pub cost: usize;
    pub benefit: usize;
    pub columns: Array<usize>;
    pub roots: Array<Region>;
    new() {
        self.owners = 0;
        self.count = 0;
        self.width = 0;
        self.cost = 0;
        self.benefit = 0;
        let columns: Array<usize> = [];
        let roots: Array<Region> = [];
        self.columns = columns;
        self.roots = roots;
    }

    pub fn plan(var self, var m: Module, graphs: Array<Builder>, nodes: Array<Vertex>, keys: Array<usize>, types: Registry): bool {
        if keys.len()>64 || keys.len()<2 { return false; }
        let first = nodes[keys[0]];
        let ty = graphs[first.id].locals[first.slot].ty;
        let key = crate.ir_collections.element_key(ty);
        let scalar = crate.hir.integer(key)<12;
        var mask: u64 = 0;
        var grows = false;
        var work: usize = 0;
        var i: usize = 0;
        self.count = keys.len();
        self.cost = keys.len()*2;
        let summary = crate.puro_fields.Summary.new();
        while i<keys.len() {
            let node = nodes[keys[i]];
            i += 1;
            let f = graphs[node.id];
            work += f.blocks.len();
            if work>8192 || !node.valid || !f.locals[node.slot].ty.equals(ty) { return false; }
            let g = Graph.new(f);
            let owner = node.def<g.n;
            var j: usize = 0;
            while j<node.methods.len() {
                let s = node.methods[j];
                if s.kind==1 && !owner { grows = true; }
                if s.kind!=1 && s.kind!=3 && s.kind!=4 && s.kind!=5 && (scalar || s.kind!=6) { return false; }
                if scalar && s.kind==5 && !g.copied(f,s.call,true) { return false; }
                j += 1;
            }
            if owner {
                self.owners += 1;
                let pc = crate.puro_regions.exact(f,g,node.methods,false);
                if pc<g.n {
                    let n = crate.puro_ranges.cardinality(f,node.def,pc,g.prev,crate.puro_ranges.production(f));
                    if n>4 { self.roots.push(Region.new(node.id,0,node.def,node.slot,2,pc,n)); }
                }
            }
            if !scalar {
                let empty: Array<usize> = [];
                var column = Column.new(node.id,node.slot);
                if !column.shape(key,empty,m,types) || !column.observe(f,g,node.methods,graphs,summary) { return false; }
                mask = mask | column.mask;
                self.columns.push(m.columns.len());
                m.columns.push(column);
            }
        }
        if self.owners==0 { return false; }
        if scalar { self.width = crate.ir_types.width(key)/8; }
        else {
            let k = self.columns[0];
            let all = m.columns[k].bytes+0;
            if mask!=0 && mask<crate.puro_columns.full_mask(m.columns[k].leaves.len()) {
                i = 0;
                while i<self.columns.len() {
                    let at = self.columns[i];
                    let width = bytes(m.columns[at],mask);
                    self.width = width;
                    self.cost += m.columns[at].cost;
                    m.columns[at].mask = mask;
                    m.columns[at].width = width;
                    i += 1;
                }
                self.benefit = (all-self.width)*keys.len();
            } else {
                self.width = all;
                let empty: Array<usize> = [];
                self.columns = empty;
            }
        }
        var active: Array<Region> = [];
        i = 0;
        while !grows && i<self.roots.len() {
            let p = self.roots[i];
            i += 1;
            if p.count>67108864/self.width { continue; }
            self.benefit += saving(p.count);
            active.push(Region.new(p.id,0,p.def,p.root,2,p.call,p.count));
        }
        self.roots = active;
        return self.columns.len()!=0 || self.roots.len()!=0;
    }

    // Connected columns are added after local region validation. Recheck
    // the shared stride and physical call sites before committing the group.
    pub fn valid(self, m: Module, functions: Array<Node>, graphs: Array<Builder>): bool {
        var i: usize = 0;
        while i<self.columns.len() {
            let c = m.columns[self.columns[i]];
            if c.mask==0 || c.mask!=m.columns[self.columns[0]].mask ||
               c.offset(c.leaves.len())!=self.width { return false; }
            let f = graphs[c.owner];
            var j: usize = 0;
            while j<c.calls.len() {
                let a = c.calls[j];
                if a.pc>=f.blocks.len() { return false; }
                let b = f.blocks[a.pc];
                if b.kind!=7 || b.op!=8 || b.slot!=a.slot ||
                   (crate.puro_graph.method(functions[b.slot].name) as usize)!=a.field ||
                   crate.ir_columns.lookup(m,c.owner,a.pc,false)<m.columns.len() { return false; }
                j += 1;
            }
            i += 1;
        }
        return true;
    }

    pub fn install(self, var m: Module, functions: Array<Node>, graphs: Array<Builder>) {
        if m.explain {
            m.explanation.append_string(fmt5("PURO connected storage: ~ owners, ~ parameters, stride ~ bytes, cost=~ benefit=~\n",number(self.owners),number(self.count-self.owners),number(self.width),number(self.cost),number(self.benefit)));
        }
        var i: usize = 0;
        while i<self.roots.len() {
            let p = self.roots[i];
            let target = graphs[p.id].blocks[p.call].slot;
            var j: usize = 0;
            while j<self.columns.len() && !(m.columns[self.columns[j]].owner==p.id && m.columns[self.columns[j]].root==p.root) { j += 1; }
            if j<self.columns.len() { m.columns[self.columns[j]].count = p.count; }
            else {
                if !contains(m.sized,target) { m.sized.push(target); }
                m.accesses.push(Use.new(p.id,p.call,p.count,4));
            }
            m.regions.push(Region.new(p.id,0,p.def,p.root,2,p.call,p.count));
            if m.explain {
                let name = functions[p.id].name;
                m.explanation.append_string(fmt3("PURO ~ local ~: reserve exactly ~ elements across calls\n",name,number(p.root),number(p.count)));
            }
            i += 1;
        }
        i = 0;
        while i<self.columns.len() {
            let index = self.columns[i];
            let c = m.columns[index];
            if m.explain && c.calls.len()!=0 {
                let name = functions[c.owner].name;
                m.explanation.append_string(fmt2("PURO ~: connected field mask 0x~\n",name,hex(c.mask)));
                var j: usize = 0;
                while j<c.writes.len() {
                    m.explanation.append_string(fmt2("PURO ~: write back field mask 0x~\n",name,hex(c.writes[j].field as u64)));
                    j += 1;
                }
            }
            m.packed.push(index);
            i += 1;
        }
    }
}

fn bytes(c: Column, mask: u64): usize {
    var width: usize = 0;
    var i: usize = 0;
    while i<c.leaves.len() {
        if (mask & crate.puro_columns.bit(i))!=0 { width += c.leaves[i].width; }
        i += 1;
    }
    return width;
}

pub fn extend(var m: Module, functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>, foreign: Array<bool>, types: Registry) {
    let nodes = collect(m,functions,graphs,effects,foreign);
    var choices: Array<Candidate> = [];
    var groups: Array<Component> = [];
    var seen: Array<bool> = [];
    while seen.len()<nodes.len() { seen.push(false); }
    var i: usize = 0;
    while i<nodes.len() && groups.len()<128 {
        let start = i+0;
        i += 1;
        if seen[start] || nodes[start].edges.len()==0 { continue; }
        var keys: Array<usize> = [];
        var work: Array<usize> = [start];
        while work.len()!=0 {
            let k = work[work.len()-1]+0;
            work.pop();
            if seen[k] { continue; }
            keys.push(k);
            seen[k] = true;
            var j: usize = 0;
            while j<nodes[k].edges.len() { work.push(nodes[k].edges[j]); j += 1; }
        }
        var group = Component.new();
        if group.plan(m,graphs,nodes,keys,types) {
            choices.push(Candidate.new(groups.len(),group.cost,group.benefit));
            groups.push(group);
        }
    }
    let mask = choose(choices,512);
    i = 0;
    while i<groups.len() {
        if selected(mask,i) {
            if groups[i].valid(m,functions,graphs) { groups[i].install(m,functions,graphs); }
            else if m.explain { m.explanation.append("PURO rejected inconsistent connected layout\n"); }
        }
        i += 1;
    }
}
