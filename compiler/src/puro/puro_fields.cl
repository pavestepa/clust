use crate.ir_format.{fmt2};
// Field paths on borrowed parameters. A returned loan is observed at
// its uses in the caller, so only non-return effects cross a call edge.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.provenance.Flow;
use crate.returns.Fact;
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.ir_text.{number,starts};
use crate.diagnostic.append_number;

fn label(kind: u8): str {
    if kind==1 { return "Read"; }
    if kind==2 { return "Write"; }
    if kind==3 { return "Return"; }
    if kind==4 { return "Retain"; }
    if kind==5 { return "Identity"; }
    return "Unknown";
}

pub class Path {
    pub kind: u8;
    pub fields: Array<usize>;
    new(kind: u8, fields: Array<usize>) {
        self.kind = kind;
        self.fields = fields;
    }

    pub fn compare(self, kind: u8, fields: Array<usize>): i32 {
        if self.kind!=kind { return if self.kind<kind {-1} else {1}; }
        var i: usize = 0;
        while i<self.fields.len() && i<fields.len() {
            if self.fields[i]!=fields[i] { return if self.fields[i]<fields[i] {-1} else {1}; }
            i += 1;
        }
        if self.fields.len()==fields.len() { return 0; }
        return if self.fields.len()<fields.len() {-1} else {1};
    }
}

pub class Effects {
    pub tracked: bool;
    pub paths: Array<Path>;
    pub order: Array<usize>;
    new(tracked: bool) {
        self.tracked = tracked;
        let paths: Array<Path> = [];
        let order: Array<usize> = [];
        self.paths = paths;
        self.order = order;
    }

    pub fn record(var self, kind: u8, fields: Array<usize>): bool {
        if self.paths.len()!=0 && self.paths[0].kind==6 { return false; }
        if kind==6 || fields.len()>8 || self.paths.len()>=128 {
            let empty: Array<usize> = [];
            let reset: Array<Path> = [];
            let first: Array<usize> = [0];
            self.paths = reset;
            self.paths.push(Path.new(6,empty));
            self.order = first;
            return true;
        }
        var i: usize = 0;
        while i<self.order.len() {
            let delta = self.paths[self.order[i]].compare(kind,fields);
            if delta==0 { return false; }
            if delta>0 { break; }
            i += 1;
        }
        var end = self.order.len();
        self.order.push(end);
        while end>i {
            let prev = self.order[end-1]+0;
            self.order[end] = prev;
            end -= 1;
        }
        self.order[i] = self.paths.len();
        self.paths.push(Path.new(kind,fields.copy()));
        return true;
    }

    pub fn explain(self, var out: String, name: String, position: usize) {
        if self.paths.len()==0 { return; }
        out.append_string(fmt2("PURO ~ parameter ~: field effects {",name,number(position)));
        var i: usize = 0;
        while i<self.order.len() {
            if i!=0 { out.append(", "); }
            let p = self.paths[self.order[i]];
            out.append("(");
            out.append(label(p.kind));
            out.append(", [");
            var j: usize = 0;
            while j<p.fields.len() {
                if j!=0 { out.append(", "); }
                append_number(out,p.fields[j]);
                j += 1;
            }
            out.append("])");
            i += 1;
        }
        out.append("}\n");
    }
}

class Link {
    pub param: usize;
    pub prefix: Array<usize>;
    pub target: usize;
    pub argument: usize;
    new(param: usize, prefix: Array<usize>, target: usize, argument: usize) {
        self.param = param;
        self.prefix = prefix;
        self.target = target;
        self.argument = argument;
    }
}

fn tracked(local: Node, types: Registry, items: Array<ModuleDecl>): bool {
    if (local.flags & 3)==0 || crate.ir_types.vector(local.ty) { return false; }
    let instance = types.find(local.ty);
    if instance<types.instances.len() {
        let kind = items[types.instances[instance].declaration].node_tag;
        return kind!=10;
    }
    let shape = types.shape(local.ty);
    return shape<types.products.len() && !types.products[shape].array;
}

fn action(op: u8): u8 {
    if op==2 || op==11 { return 1; }
    if op==13 { return 5; }
    if op==3 || op==17 || op==18 || op==19 || op==20 || op==21 || op==16 || op==9 || op==10 { return 4; }
    if op==8 || op==1 || op==5 || op==7 { return 6; }
    return 0;
}

pub class Summary {
    pub base: Array<usize>;
    pub slots: Array<Effects>;
    pub links: Array<Link>;
    pub first: Array<usize>;
    new() {
        let base: Array<usize> = [];
        let slots: Array<Effects> = [];
        let links: Array<Link> = [];
        let first: Array<usize> = [];
        self.base = base;
        self.slots = slots;
        self.links = links;
        self.first = first;
    }

    pub fn record(var self, index: usize, effect: u8, path: Array<usize>): bool {
        let saved = self.slots[index];
        if saved.paths.len()!=0 && saved.paths[0].kind==6 { return false; }
        var copy = Effects.new(saved.tracked);
        var i: usize = 0;
        while i<saved.paths.len() {
            copy.paths.push(Path.new(saved.paths[i].kind,saved.paths[i].fields.copy()));
            i += 1;
        }
        copy.order = saved.order.copy();
        if !copy.record(effect,path) { return false; }
        self.slots[index] = copy;
        return true;
    }

    fn observe(var self, f: Builder, base: usize, flow: Flow, pc: usize, p: Node, kind: u8, target: usize, arg: usize) {
        let origins = flow.resolve(pc,p);
        var i: usize = 0;
        while i<origins.places.len() {
            let place = origins.places[i];
            i += 1;
            var j: usize = 0;
            while j<f.parameters.len() && f.parameters[j]!=place.slot { j += 1; }
            if j==f.parameters.len() || !self.slots[base+j].tracked { continue; }
            let pos = base+j;
            var fields: Array<usize> = [];
            j = 0;
            while j<place.children.len() && place.children[j].kind==2 {
                fields.push(place.children[j].slot);
                j += 1;
            }
            if j<place.children.len() { self.record(pos,6,fields); }
            else if target!=0 { self.links.push(Link.new(pos,fields,target-1,arg)); }
            else { self.record(pos,kind,fields); }
        }
    }

    pub fn scan(var self, f: Builder, opaque: bool, facts: Array<Fact>, writes: Array<Fact>, types: Registry, items: Array<ModuleDecl>) {
        let base = self.slots.len();
        self.base.push(base);
        self.first.push(self.links.len());
        var active = false;
        var i: usize = 0;
        while i<f.parameters.len() {
            let track = tracked(f.locals[f.parameters[i]],types,items);
            var effects = Effects.new(track);
            if track {
                if opaque || f.blocks.len()>2048 || f.locals.len()>4096 {
                    let empty: Array<usize> = [];
                    effects.record(6,empty);
                } else { active = true; }
            }
            self.slots.push(effects);
            i += 1;
        }
        if !active { return; }
        let flow = Flow.new(f,facts,writes,types,items);
        i = 0;
        while i<f.blocks.len() {
            let b = f.blocks[i];
            if b.kind==2 && b.target.kind==2 { self.observe(f,base,flow,i,b.target,3,0,0); }
            if b.kind==7 {
                if b.target.children.len()!=0 { self.observe(f,base,flow,i,b.target,2,0,0); }
                let kind = action(b.op);
                if kind!=0 {
                    var j: usize = 0;
                    while j<b.args.len() {
                        if b.args[j].kind==2 {
                            // The callable occupies argument zero. Only a closed set
                            // of synchronous targets can contribute precise paths.
                            if b.op==20 && b.slot==0 && j>0 && b.name.len()!=0 {
                                var targets = crate.flow.Callees.new(b);
                                var fuel: usize = 8;
                                while targets.more && fuel>0 {
                                    let to = targets.next(b);
                                    self.observe(f,base,flow,i,b.args[j],kind,to+1,j-1);
                                    fuel -= 1;
                                }
                                if targets.more { self.observe(f,base,flow,i,b.args[j],6,0,0); }
                            } else {
                                let target = if b.op==8 {b.slot+1} else {0};
                                self.observe(f,base,flow,i,b.args[j],kind,target,j);
                            }
                        }
                        j += 1;
                    }
                }
            }
            i += 1;
        }
    }

    pub fn update(var self, id: usize): bool {
        var changed = false;
        var i = self.first[id]+0;
        while i<self.first[id+1] {
            let slot = self.links[i].param+0;
            let target = self.links[i].target+0;
            let to = self.base[target]+self.links[i].argument;
            let prefix = self.links[i].prefix.copy();
            i += 1;
            if to>=self.base[target+1] || !self.slots[to].tracked {
                if self.record(slot,6,prefix) { changed = true; }
                continue;
            }
            var j: usize = 0;
            let limit = self.slots[to].paths.len();
            while j<limit && j<self.slots[to].paths.len() {
                let effect = self.slots[to].paths[j].kind+0;
                let suffix = self.slots[to].paths[j].fields.copy();
                j += 1;
                if effect==3 { continue; }
                var path = prefix.copy();
                var k: usize = 0;
                while k<suffix.len() { path.push(suffix[k]); k += 1; }
                if self.record(slot,effect,path) { changed = true; }
            }
        }
        return changed;
    }
}

pub fn infer(var out: String, explain: bool, functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>, foreign: Array<bool>,
             facts: Array<Fact>, writes: Array<Fact>, types: Registry, items: Array<ModuleDecl>): Summary {
    var summary = Summary.new();
    var edges = crate.calls.Edges.new();
    var i: usize = 0;
    while i<graphs.len() {
        let opaque = effects[i] || foreign[i] || starts(functions[i].name,"$");
        summary.scan(graphs[i],opaque,facts,writes,types,items);
        var j = summary.first[i]+0;
        while j<summary.links.len() { edges.add(summary.links[j].target); j += 1; }
        edges.finish();
        i += 1;
    }
    summary.first.push(summary.links.len());
    summary.base.push(summary.slots.len());
    var sweep = crate.calls.Sweep.new(edges);
    while sweep.component(edges) {
        // The worklist shrinks between rounds. Remember every member of
        // a recursive component so a timeout cannot publish partial facts.
        var members: Array<usize> = [];
        if sweep.cyclic { members = sweep.work.copy(); }
        var round: usize = 0;
        while sweep.work.len()!=0 {
            if round>=128 {
                let empty: Array<usize> = [];
                i = 0;
                while i<members.len() {
                    let id = members[i];
                    var pos = summary.base[id]+0;
                    while pos<summary.base[id+1] {
                        if summary.slots[pos].tracked { summary.record(pos,6,empty); }
                        pos += 1;
                    }
                    i += 1;
                }
                if explain { out.append_string(fmt2("PURO ~: field budget exhausted for ~ functions\n",functions[sweep.root].name,number(members.len()))); }
                sweep.end_round(empty);
                break;
            }
            var changed: Array<usize> = [];
            i = 0;
            while i<sweep.work.len() {
                let id = sweep.work[i];
                if summary.update(id) { changed.push(id); }
                i += 1;
            }
            sweep.end_round(changed);
            round += 1;
        }
    }
    i = 0;
    while explain && i<graphs.len() {
        var j = summary.base[i]+0;
        while j<summary.base[i+1] {
            summary.slots[j].explain(out,functions[i].name,j-summary.base[i]);
            j += 1;
        }
        i += 1;
    }
    return summary;
}
