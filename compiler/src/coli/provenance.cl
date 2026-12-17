// A loan identifies its creation site and targets. Bindings identify
// the places currently carrying it. Copying a descriptor preserves the
// loan even when the original temporary has already left scope.
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.live.Liveness;
use crate.returns.{prefix,before,equal};
use crate.flow.{Block,Builder};
use crate.returns.Fact;
use crate.calls.Edges;
use crate.hir.{Node,copy_place};

pub fn contains(ids: Array<usize>, value: usize): bool {
    var i: usize = 0;
    while i<ids.len() {
        if ids[i]==value { return true; }
        i += 1;
    }
    return false;
}

fn insert(var ids: Array<usize>, value: usize) {
    var i: usize = 0;
    while i<ids.len() && ids[i]<value { i += 1; }
    if i<ids.len() && ids[i]==value { return; }
    var j = ids.len();
    ids.push(value);
    while j>i {
        let old = ids[j-1];
        ids[j] = old;
        j -= 1;
    }
    ids[i] = value;
}

fn same_ids(a: Array<usize>, b: Array<usize>): bool {
    if a.len()!=b.len() { return false; }
    var i: usize = 0;
    while i<a.len() {
        if a[i]!=b[i] { return false; }
        i += 1;
    }
    return true;
}

fn append(var path: Node, suffix: Node, start: usize) {
    var i = start;
    while i<suffix.children.len() {
        path.children.push(copy_place(suffix.children[i]));
        i += 1;
    }
}

// Places and parents are possible origins. Only the ancestors common
// to every alternative grant permission to access through a live loan.
pub class Origin {
    pub places: Array<Node>;
    pub parents: Array<usize>;
    pub ancestors: Array<usize>;
    new() {
        let places: Array<Node> = [];
        let parents: Array<usize> = [];
        let ancestors: Array<usize> = [];
        self.places = places;
        self.parents = parents;
        self.ancestors = ancestors;
    }

    pub fn add(var self, path: Node) {
        var i: usize = 0;
        while i<self.places.len() && before(self.places[i],path) { i += 1; }
        if i<self.places.len() && !before(path,self.places[i]) { return; }
        var j = self.places.len();
        self.places.push(copy_place(path));
        if i==j { return; }
        while j>i {
            let old = copy_place(self.places[j-1]);
            self.places[j] = old;
            j -= 1;
        }
        self.places[i] = copy_place(path);
    }

    pub fn same(self, other: Origin): bool {
        if self.places.len()!=other.places.len() || !same_ids(self.parents,other.parents) ||
           !same_ids(self.ancestors,other.ancestors) { return false; }
        var i: usize = 0;
        while i<self.places.len() {
            if before(self.places[i],other.places[i]) || before(other.places[i],self.places[i]) { return false; }
            i += 1;
        }
        return true;
    }

    pub fn merge(var self, origin: Origin) {
        if origin.places.len()==0 { return; }
        var i: usize = 0;
        while i<origin.parents.len() {
            insert(self.parents,origin.parents[i]);
            i += 1;
        }
        if self.places.len()==0 { self.ancestors = origin.ancestors.copy(); }
        else {
            var keep: Array<usize> = [];
            i = 0;
            while i<self.ancestors.len() {
                let prior = self.ancestors[i];
                if contains(origin.ancestors,prior) { keep.push(prior); }
                i += 1;
            }
            self.ancestors = keep;
        }
        i = 0;
        while i<origin.places.len() { self.add(origin.places[i]); i += 1; }
    }

    pub fn through(var self, loan: usize, previous: Origin) {
        insert(self.parents,loan);
        insert(self.ancestors,loan);
        var i: usize = 0;
        while i<previous.parents.len() { insert(self.parents,previous.parents[i]); i += 1; }
        i = 0;
        while i<previous.ancestors.len() { insert(self.ancestors,previous.ancestors[i]); i += 1; }
    }
}

// A dynamic subscript can read any element. Only an exact prefix can
// discard a binding on replacement.
pub fn compatible(path: Node, slot: Node): bool {
    if path.slot!=slot.slot || path.children.len()>slot.children.len() { return false; }
    var i: usize = 0;
    while i<path.children.len() {
        let a = path.children[i];
        let b = slot.children[i];
        if (a.kind!=b.kind || a.slot!=b.slot) &&
           !(a.kind>=4 && b.kind>=4 && (a.kind==4 || b.kind==4)) { return false; }
        i += 1;
    }
    return true;
}

pub class Bindings {
    pub paths: Array<Node>;
    pub loans: Array<usize>;
    new() {
        let paths: Array<Node> = [];
        let loans: Array<usize> = [];
        self.paths = paths;
        self.loans = loans;
    }

    pub fn bind(var self, path: Node, loan: usize) {
        var i: usize = 0;
        while i<self.loans.len() {
            if self.loans[i]==loan && equal(self.paths[i],path) { return; }
            i += 1;
        }
        self.paths.push(copy_place(path));
        self.loans.push(loan);
    }

    pub fn resolve(self, origins: Array<Origin>, path: Node): Origin {
        var current = Origin.new();
        var root = Node.new(2,path.span);
        root.slot = path.slot;
        current.places.push(root);
        var i: usize = 0;
        while i<path.children.len() {
            let step = path.children[i];
            var j: usize = 0;
            if step.kind==1 {
                var next = Origin.new();
                while j<current.places.len() {
                    let slot = current.places[j];
                    var k: usize = 0;
                    while k<self.paths.len() {
                        if self.paths[k].children.len()==slot.children.len() && compatible(slot,self.paths[k]) {
                            let loan = self.loans[k];
                            var part = Origin.new();
                            part.merge(origins[loan]);
                            part.through(loan,current);
                            next.merge(part);
                        }
                        k += 1;
                    }
                    j += 1;
                }
                current = next;
            } else {
                while j<current.places.len() {
                    var projected = copy_place(current.places[j]);
                    projected.children.push(copy_place(step));
                    current.places[j] = projected;
                    j += 1;
                }
            }
            i += 1;
        }
        return current;
    }

    // Retain a descriptor read through any live wrapper, including
    // wrappers reached only through another borrowed value.
    pub fn active(self, id: usize, live: Liveness, origins: Array<Origin>): Array<usize> {
        var ids: Array<usize> = [];
        var i: usize = 0;
        while i<self.paths.len() {
            if live.active(id,self.paths[i].slot) { insert(ids,self.loans[i]); }
            i += 1;
        }
        var previous: usize = 0;
        while ids.len()!=previous {
            previous = ids.len();
            i = 0;
            while i<self.paths.len() {
                let loan = self.loans[i];
                if !contains(ids,loan) {
                    var j: usize = 0;
                    while j<ids.len() {
                        let places = origins[ids[j]].places;
                        var k: usize = 0;
                        while k<places.len() && !compatible(places[k],self.paths[i]) { k += 1; }
                        if k<places.len() { insert(ids,loan); break; }
                        j += 1;
                    }
                }
                i += 1;
            }
        }
        return ids;
    }
}

// One definition per direct borrow, external parameter component,
// returned component or may-write. The site of a parameter is the sentinel
// after the final block. A write can be visible on either call exit.
pub class Definition {
    pub site: usize;
    pub slot: Node;
    pub sources: Origin;
    pub exclusive: bool;
    pub write: bool;
    new(site: usize, slot: Node, exclusive: bool, write: bool) {
        self.site = site;
        self.slot = copy_place(slot);
        self.exclusive = exclusive;
        self.write = write;
        self.sources = Origin.new();
    }
}

fn actual(block: Block, path: Node): Node {
    let offset: usize = if block.op==20 {1} else {0};
    let index = path.slot+offset;
    if index>=block.args.len() || block.args[index].kind==3 { return Node.new(0,path.span); }
    var result = copy_place(block.args[index]);
    append(result,path,0);
    return result;
}

fn components(block: Block, site: usize, fact: Fact, write: bool, var defs: Array<Definition>) {
    var i: usize = 0;
    while i<fact.components.len() {
        let slot = fact.components[i].slot;
        var target = if write {actual(block,slot)} else {copy_place(block.target)};
        if !write { append(target,slot,0); }
        var entry = Definition.new(site,target,false,write);
        while i<fact.components.len() && equal(slot,fact.components[i].slot) {
            let source = actual(block,fact.components[i].source);
            if source.kind!=0 { entry.sources.add(source); }
            i += 1;
        }
        if target.kind==2 && entry.sources.places.len()!=0 { defs.push(entry); }
    }
}

fn definitions(body: Builder, summaries: Array<Fact>, writes: Array<Fact>, seeds: Array<Fact>,
               var defs: Array<Definition>, var initial: Bindings): bool {
    var stored = false;
    var i: usize = 0;
    while i<body.blocks.len() {
        let block = body.blocks[i];
        if block.kind==7 {
            let mode = body.locals[block.target.slot].flags & 3;
            // The storage-view intrinsic returns a loan from argument zero.
            if block.op==4 || block.op==12 || block.op==16 || block.op==17 {
                var entry = Definition.new(i,block.target,(block.op==4 || block.op==16) && mode==2,false);
                entry.sources.add(block.args[0]);
                defs.push(entry);
            } else if (block.op==8 || block.op==20) && mode!=0 {
                // All candidate functions produce one loan at this site.
                // Keep its possible owners together for conflict diagnostics.
                var entry = Definition.new(i,block.target,mode==2,false);
                var targets = crate.flow.Callees.new(block);
                while targets.more {
                    let target = targets.next(block);
                    if target>=summaries.len() { continue; }
                    let paths = summaries[target].origins;
                    var j: usize = 0;
                    while j<paths.len() {
                        let path = actual(block,paths[j]);
                        if path.kind!=0 { entry.sources.add(path); }
                        j += 1;
                    }
                }
                if entry.sources.places.len()!=0 { defs.push(entry); }
            }
            if block.op==17 || block.op==18 { stored = true; }
        }
        i += 1;
    }
    i = 0;
    while i<body.parameters.len() {
        let local = body.parameters[i];
        let mode = body.locals[local].flags & 3;
        if mode!=0 {
            let parameter = body.locals[local];
            var root = Node.new(2,parameter.span);
            root.slot = local;
            var entry = Definition.new(body.blocks.len(),root,mode==2,false);
            entry.sources.add(root);
            initial.bind(root,defs.len());
            defs.push(entry);
        }
        var j: usize = 0;
        while j<seeds[i].components.len() {
            let part = seeds[i].components[j];
            var path = copy_place(part.slot);
            path.slot = local;
            var entry = Definition.new(body.blocks.len(),path,false,false);
            entry.sources.add(part.source);
            initial.bind(path,defs.len());
            defs.push(entry);
            stored = true;
            j += 1;
        }
        i += 1;
    }
    let count = defs.len();
    var pass: usize = 0;
    while pass<2 {
        i = 0;
        while i<body.blocks.len() {
            let block = body.blocks[i];
            if block.kind==7 && (block.op==8 || block.op==20) {
                var targets = crate.flow.Callees.new(block);
                while targets.more {
                    let target = targets.next(block);
                    if pass==0 && target<summaries.len() && summaries[target].origins.len()==0 {
                        components(block,i,summaries[target],false,defs);
                    }
                    if pass==1 && target<writes.len() { components(block,i,writes[target],true,defs); }
                }
            }
            i += 1;
        }
        pass += 1;
    }
    return stored || defs.len()!=count;
}

fn carry(input: Bindings, origins: Array<Origin>, source: Node, target: Node, load: bool,
            var output: Bindings) {
    let places = input.resolve(origins,source);
    var i: usize = 0;
    while i<places.places.len() {
        let path = places.places[i];
        var j: usize = 0;
        while j<input.paths.len() {
            if compatible(path,input.paths[j]) {
                var slot = copy_place(target);
                if !load { append(slot,input.paths[j],path.children.len()); }
                output.bind(slot,input.loans[j]);
            }
            j += 1;
        }
        i += 1;
    }
}

fn produce(body: Builder, block: Block, input: Bindings, origins: Array<Origin>, target: Node,
           var output: Bindings) {
    let op = block.op;
    if op==2 || op==3 || op==18 || ((op==1 || op==15) && block.args[0].kind==1) {
        carry(input,origins,block.args[0],target,op==18,output);
    } else if op==9 || op==10 {
        let key = body.locals[block.target.slot].ty;
        let array = key.len()>0 && key.at(0)==123;
        var i: usize = 0;
        while i<block.args.len() {
            if block.args[i].kind==1 {
                var field = copy_place(target);
                if op==10 {
                    var tag = Node.new(3,block.span);
                    tag.slot = block.slot;
                    field.children.push(tag);
                }
                var part = Node.new(if array {5} else {2},block.span);
                part.slot = i;
                field.children.push(part);
                carry(input,origins,block.args[i],field,false,output);
            }
            i += 1;
        }
    }
}

fn overwritten(targets: Origin, path: Node): bool {
    var i: usize = 0;
    while i<targets.places.len() {
        if prefix(targets.places[i],path) { return true; }
        i += 1;
    }
    return false;
}

fn consumed(block: Block, path: Node, moved: Origin, owners: Array<bool>, success: bool): bool {
    if block.op==3 { return moved.places.len()==1 && prefix(moved.places[0],path); }
    let staged = block.op==1 || block.op==9 || block.op==10 || block.op==15;
    if !owners[path.slot] || !crate.exits.consumes(block,success || staged) { return false; }
    var i: usize = if block.op==20 {1} else {0};
    while i<block.args.len() {
        if block.args[i].kind==1 && block.args[i].slot==path.slot { return true; }
        i += 1;
    }
    return false;
}

fn advance(body: Builder, id: usize, input: Bindings, origins: Array<Origin>,
           defs: Array<Definition>, events: Edges, owners: Array<bool>, stored: bool, success: bool): Bindings {
    let block = body.blocks[id];
    var output = Bindings.new();
    let evaluate = block.kind==7;
    let targets = if success && evaluate {input.resolve(origins,block.target)} else {Origin.new()};
    let moved = if stored && evaluate && block.op==3 {input.resolve(origins,block.args[0])} else {Origin.new()};
    var i: usize = 0;
    while i<input.paths.len() {
        let path = input.paths[i];
        let parameter = path.children.len()==0 && (body.locals[path.slot].flags & 3)!=0 && contains(body.parameters,path.slot);
        if !(block.kind==5 && contains(block.ends,path.slot)) &&
           !(evaluate && !parameter && (overwritten(targets,path) ||
             (stored && consumed(block,path,moved,owners,success)))) {
            output.bind(path,input.loans[i]);
        }
        i += 1;
    }
    if !evaluate { return output; }
    if stored && success && input.paths.len()!=0 {
        i = 0;
        while i<targets.places.len() {
            produce(body,block,input,origins,targets.places[i],output);
            i += 1;
        }
    }
    i = events.starts[id];
    while i<events.starts[id+1] {
        let loan = events.targets[i];
        let def = defs[loan];
        if success || def.write {
            let places = input.resolve(origins,def.slot);
            var j: usize = 0;
            while j<places.places.len() { output.bind(places.places[j],loan); j += 1; }
        }
        i += 1;
    }
    return output;
}

// Revisit a successor only when a binding is added. In bodies without
// embedded descriptors, a holder with no further use can be forgotten.
// With embedded descriptors, indirect readers can keep the binding live.
fn visit(var rows: Array<Bindings>, var work: Array<usize>, var queued: Array<bool>,
         next: usize, output: Bindings, live: Liveness, stored: bool) {
    if output.loans.len()==0 { return; }
    let n = rows[next].loans.len();
    var merged = Bindings.new();
    var i: usize = 0;
    while i<n {
        merged.bind(rows[next].paths[i],rows[next].loans[i]);
        i += 1;
    }
    i = 0;
    while i<output.loans.len() {
        if stored || live.active(next,output.paths[i].slot) {
            merged.bind(output.paths[i],output.loans[i]);
        }
        i += 1;
    }
    if merged.loans.len()==n { return; }
    rows[next] = merged;
    if !queued[next] {
        work.push(next);
        queued[next] = true;
    }
}

fn solve(body: Builder, live: Liveness, defs: Array<Definition>, events: Edges,
         owners: Array<bool>, stored: bool, var rows: Array<Bindings>, var origins: Array<Origin>) {
    var changed = true;
    while changed {
        changed = false;
        var work: Array<usize> = [];
        var queued: Array<bool> = [];
        while work.len()<body.blocks.len() { let id = work.len(); work.push(id); queued.push(true); }
        var k: usize = 0;
        while k<work.len() {
            let id = work[k];
            k += 1;
            queued[id] = false;
            let block = body.blocks[id];
            if block.kind<3 { continue; }
            var i = events.starts[id];
            while i<events.starts[id+1] {
                let loan = events.targets[i];
                i += 1;
                // Freeze a cyclic origin before a projected reborrow can
                // grow without bound. The validator rejects the cycle.
                if contains(origins[loan].parents,loan) { continue; }
                var next = Origin.new();
                let sources = defs[loan].sources.places;
                var j: usize = 0;
                while j<sources.len() {
                    let source = rows[id].resolve(origins,sources[j]);
                    next.merge(source);
                    j += 1;
                }
                if !origins[loan].same(next) {
                    origins[loan] = next;
                    changed = true;
                }
            }
            let success = advance(body,id,rows[id],origins,defs,events,owners,stored,true);
            visit(rows,work,queued,block.next,success,live,stored);
            if block.kind==4 || block.kind>=6 {
                let failure = advance(body,id,rows[id],origins,defs,events,owners,stored,false);
                visit(rows,work,queued,block.other,failure,live,stored);
            }
        }
    }
}

pub class Flow {
    pub defs: Array<Definition>;
    pub rows: Array<Bindings>;
    pub incoming: Edges;
    pub origins: Array<Origin>;
    pub cyclic: Array<bool>;
    pub owners: Array<bool>;
    pub drops: Array<bool>;
    pub live: Liveness;
    new(body: Builder, summaries: Array<Fact>, writes: Array<Fact>, types: Registry, items: Array<ModuleDecl>) {
        var defs: Array<Definition> = [];
        var initial = Bindings.new();
        let seeds = crate.returns.parameter_loans(body,types);
        let stored = definitions(body,summaries,writes,seeds,defs,initial);
        var rows: Array<Bindings> = [];
        var origins: Array<Origin> = [];
        var incoming = Edges.new();
        var cyclic: Array<bool> = [];
        var drops: Array<bool> = [];
        var owners: Array<bool> = [];
        var live = Liveness.new();
        if defs.len()!=0 {
            var sites = Edges.new();
            var i: usize = 0;
            while i<defs.len() {
                var origin = Origin.new();
                if defs[i].site<body.blocks.len() { sites.add(defs[i].site); }
                else { origin.merge(defs[i].sources); }
                sites.finish();
                origins.push(origin);
                i += 1;
            }
            while sites.len()<body.blocks.len() { sites.finish(); }
            let events = sites.reverse();
            rows.push(initial);
            while rows.len()<body.blocks.len() { rows.push(Bindings.new()); }
            i = 0;
            while i<body.locals.len() {
                let local = body.locals[i];
                owners.push(stored && (local.flags & 3)==0 && (crate.reachability.properties(local.ty,types,items) & 4)!=0);
                if !stored { drops.push(false); }
                i += 1;
            }
            if stored { drops = crate.cleanup_loans.observations(body,types,items); }
            live.analyze(body,drops);
            solve(body,live,defs,events,owners,stored,rows,origins);
            i = 0;
            while i<rows.len() {
                let ids = rows[i].active(i,live,origins);
                var j: usize = 0;
                while j<ids.len() { incoming.add(ids[j]); j += 1; }
                incoming.finish();
                cyclic.push(false);
                i += 1;
            }
            i = 0;
            while i<defs.len() {
                if contains(origins[i].parents,i) { cyclic[defs[i].site] = true; }
                i += 1;
            }
        }
        self.live = live;
        self.drops = drops;
        self.owners = owners;
        self.cyclic = cyclic;
        self.defs = defs;
        self.rows = rows;
        self.origins = origins;
        self.incoming = incoming;
    }

    pub fn resolve(self, id: usize, path: Node): Origin {
        return self.rows[id].resolve(self.origins,path);
    }
}
