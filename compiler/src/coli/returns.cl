// Result origins describe lifetime dependencies, never runtime addresses.
// A summary uses parameter positions. A local dependency is encoded above
// that range so that any escaping owner can be diagnosed after convergence.
use crate.hir.{Node,copy_place};
use crate.flow.{Builder,Block};
use crate.calls.{Edges,Sweep};
use core.string.String;
use core.option.Option;

pub fn prefix(a: Node, b: Node): bool {
    if a.slot!=b.slot || a.children.len()>b.children.len() { return false; }
    var i: usize = 0;
    while i<a.children.len() {
        if a.children[i].kind!=b.children[i].kind || a.children[i].slot!=b.children[i].slot { return false; }
        i += 1;
    }
    return true;
}

pub fn before(a: Node, b: Node): bool {
    if a.slot!=b.slot { return a.slot<b.slot; }
    var i: usize = 0;
    while i<a.children.len() && i<b.children.len() {
        if a.children[i].kind!=b.children[i].kind { return a.children[i].kind<b.children[i].kind; }
        if a.children[i].slot!=b.children[i].slot { return a.children[i].slot<b.children[i].slot; }
        i += 1;
    }
    return a.children.len()<b.children.len();
}

fn extend(var path: Node, suffix: Node, start: usize) {
    var i = start;
    while i<suffix.children.len() && suffix.children[i].kind!=4 {
        path.children.push(copy_place(suffix.children[i]));
        i += 1;
    }
    if path.children.len()>32 { path.children.clear(); }
}

pub fn equal(a: Node, b: Node): bool {
    return a.children.len()==b.children.len() && prefix(a,b);
}

fn exported(path: Node, body: Builder): Node {
    var result = copy_place(path);
    var p: usize = 0;
    while p<body.parameters.len() && body.parameters[p]!=path.slot { p += 1; }
    result.slot = if p==body.parameters.len() {p+path.slot} else {p};
    return result;
}

// A slot is relative to the containing value. The source still identifies
// a local until the completed result is exported to a caller.
pub class Component {
    pub slot: Node;
    pub source: Node;
    new(slot: Node, source: Node) {
        self.slot = copy_place(slot);
        self.source = copy_place(source);
    }

    pub fn same(self, slot: Node, source: Node): bool {
        return equal(self.slot,slot) && equal(self.source,source);
    }
}

pub class Fact {
    pub owned: bool;
    pub readonly: bool;
    pub origins: Array<Node>;
    pub components: Array<Component>;
    new(owned: bool) {
        self.owned = owned;
        self.readonly = false;
        let origins: Array<Node> = [];
        self.origins = origins;
        let components: Array<Component> = [];
        self.components = components;
    }

    pub fn bind(var self, slot: Node, source: Node) {
        var i: usize = 0;
        while i<self.components.len() {
            let item = self.components[i];
            if item.same(slot,source) { return; }
            if before(slot,item.slot) || (equal(slot,item.slot) && before(source,item.source)) { break; }
            i += 1;
        }
        var end = self.components.len();
        self.components.push(Component.new(slot,source));
        while end>i {
            let previous = self.components[end-1]; let old = Component.new(previous.slot,previous.source);
            self.components[end] = old;
            end -= 1;
        }
        self.components[i] = Component.new(slot,source);
    }

    pub fn copy_components(var self, source: Fact, path: Node, offset: usize) {
        var i: usize = 0;
        while i<source.components.len() {
            let part = source.components[i];
            var j = offset;
            while j<path.children.len() && j-offset<part.slot.children.len() {
                let x = path.children[j];
                let y = part.slot.children[j-offset];
                if (x.kind!=y.kind || x.slot!=y.slot) && !(x.kind>=4 && y.kind>=4 && (x.kind==4 || y.kind==4)) { break; }
                j += 1;
            }
            if j==path.children.len() {
                var slot = Node.new(2,path.span);
                extend(slot,part.slot,j-offset);
                self.bind(slot,part.source);
            }
            i += 1;
        }
    }

    pub fn same(self, next: Fact): bool {
        if self.owned!=next.owned || self.readonly!=next.readonly || self.origins.len()!=next.origins.len() { return false; }
        var i: usize = 0;
        if self.components.len()!=next.components.len() { return false; }
        while i<self.components.len() {
            if !self.components[i].same(next.components[i].slot,next.components[i].source) { return false; }
            i += 1;
        }
        i = 0;
        while i<self.origins.len() {
            if self.origins[i].children.len()!=next.origins[i].children.len() || !prefix(self.origins[i],next.origins[i]) { return false; }
            i += 1;
        }
        return true;
    }

    // Sort before publishing a fact. Never attach a callee's dynamic
    // subscript slot to a caller. The containing value is sufficient.
    pub fn add(var self, path: Node) {
        var i: usize = 0;
        var count: usize = 0;
        while i<self.origins.len() {
            if self.origins[i].slot==path.slot {
                if prefix(self.origins[i],path) { return; }
                count += 1;
            }
            i += 1;
        }
        var item = copy_place(path);
        if count>=64 { item.children.clear(); }
        var position: usize = 0;
        var keep: usize = 0;
        i = 0;
        while i<self.origins.len() {
            if !prefix(item,self.origins[i]) {
                if before(self.origins[i],item) { position += 1; }
                if keep!=i {
                    let old = copy_place(self.origins[i]);
                    self.origins[keep] = old;
                }
                keep += 1;
            }
            i += 1;
        }
        while self.origins.len()>keep { self.origins.pop(); }
        self.origins.push(copy_place(item));
        while keep>position {
            let old = copy_place(self.origins[keep-1]);
            self.origins[keep] = old;
            keep -= 1;
        }
        self.origins[position] = item;
    }

    pub fn merge(var self, next: Fact) {
        self.owned = self.owned || next.owned;
        self.readonly = self.readonly || next.readonly;
        var i: usize = 0;
        while i<next.origins.len() { self.add(next.origins[i]); i += 1; }
        i = 0;
        while i<next.components.len() {
            self.bind(next.components[i].slot,next.components[i].source);
            i += 1;
        }
    }

    pub fn projected(self, path: Node, offset: usize): Fact {
        var result = Fact.new(self.owned);
        result.readonly = self.readonly;
        var i: usize = 0;
        while i<self.origins.len() {
            var origin = copy_place(self.origins[i]);
            extend(origin,path,offset);
            result.add(origin);
            i += 1;
        }
        result.copy_components(self,path,offset);
        return result;
    }

    pub fn external(self, body: Builder): Fact {
        var result = Fact.new(self.owned);
        result.readonly = self.readonly;
        var i: usize = 0;
        while i<self.origins.len() {
            result.add(exported(self.origins[i],body));
            i += 1;
        }
        i = 0;
        while i<self.components.len() {
            result.bind(self.components[i].slot,exported(self.components[i].source,body));
            i += 1;
        }
        return result;
    }
}

// States copy only indices. Entries in the per-function pool are immutable
// once published. Zero is bottom and one is an independent owned value.
class State {
    pub slots: Array<usize>;
    pub seen: bool;
    new() {
        let slots: Array<usize> = [];
        self.slots = slots;
        self.seen = false;
    }

    pub fn borrow(self, facts: Array<Fact>, path: Node, readonly: bool): Fact {
        let current = facts[self.slots[path.slot]];
        let indirect = path.children.len()>0 && path.children[0].kind==1;
        if !current.owned && current.origins.len()>0 {
            var result = current.projected(path,if indirect {1} else {0});
            result.readonly = result.readonly || readonly;
            return result;
        }
        var result = Fact.new(false);
        result.readonly = readonly;
        var origin = Node.new(2,path.span);
        origin.slot = path.slot;
        extend(origin,path,if indirect {1} else {0});
        result.add(origin);
        result.copy_components(current,path,if indirect {1} else {0});
        return result;
    }

    pub fn read(self, facts: Array<Fact>, value: Node, body: Builder, operand: bool): Fact {
        if value.kind==3 { return Fact.new(true); }
        let mode = body.locals[value.slot].flags;
        let indirect = value.children.len()>0 && value.children[0].kind==1;
        if value.kind==2 && (operand || indirect) {
            let readonly = (mode & 3)==1 || (operand && (mode & 7)==0);
            return self.borrow(facts,value,readonly);
        }
        return facts[self.slots[value.slot]].projected(value,0);
    }

    pub fn replace(self, facts: Array<Fact>, path: Node, value: Fact): Fact {
        let old = facts[self.slots[path.slot]];
        var result = Fact.new(old.owned);
        result.readonly = old.readonly;
        var i: usize = 0;
        while i<old.origins.len() { result.add(old.origins[i]); i += 1; }
        var target = copy_place(path);
        target.slot = 0;
        var dynamic = false;
        i = 0;
        while i<path.children.len() {
            if path.children[i].kind==4 { dynamic = true; }
            i += 1;
        }
        i = 0;
        while i<old.components.len() {
            let item = old.components[i];
            if dynamic || !prefix(target,item.slot) { result.bind(item.slot,item.source); }
            i += 1;
        }
        i = 0;
        while i<value.components.len() {
            var field = copy_place(target);
            extend(field,value.components[i].slot,0);
            result.bind(field,value.components[i].source);
            i += 1;
        }
        return result;
    }

    // A runtime index is a local ID. For exported writes retain the
    // extent as an internal wildcard until both paths can be expanded.
    pub fn capture(self, facts: Array<Fact>, path: Node, readonly: bool, writing: bool): Fact {
        if !writing { return self.borrow(facts,path,readonly); }
        var exact = copy_place(path);
        var i: usize = 0;
        while i<exact.children.len() {
            if exact.children[i].kind==4 {
                exact.children[i].kind = 6;
                exact.children[i].slot = exact.children[i].parameter;
            }
            i += 1;
        }
        return self.borrow(facts,exact,readonly);
    }

    // Instantiate a result field or a write using the same argument
    // substitution. A symbolic dereference selects the external owner of
    // an input field, independently of the lifetime of the wrapper.
    fn component(self, facts: Array<Fact>, source: Node, path: Node, field: Node,
                 writing: bool, var payload: Fact) {
        var j: usize = 0;
        let value = self.capture(facts,source,true,writing);
        var offset: usize = 0;
        while offset<path.children.len() && path.children[offset].kind!=1 { offset += 1; }
        if offset==path.children.len() {
            j = 0;
            while j<value.origins.len() {
                var origin = copy_place(value.origins[j]);
                extend(origin,path,0);
                payload.bind(field,origin);
                j += 1;
            }
        } else {
            var wanted = Node.new(2,path.span);
            j = 0;
            while j<offset { wanted.children.push(copy_place(path.children[j])); j += 1; }
            j = 0;
            while j<value.components.len() {
                if equal(wanted,value.components[j].slot) {
                    var origin = copy_place(value.components[j].source);
                    extend(origin,path,offset+1);
                    payload.bind(field,origin);
                }
                j += 1;
            }
        }
    }

    // The freshly allocated receiver is supplied directly to the initializer.
    // Its fields are visible to CompleteClass and subsequent returns.
    pub fn initialized(self, facts: Array<Fact>, block: Block, writes: Fact): Fact {
        var value = Fact.new(true);
        var i: usize = 0;
        while i<writes.components.len() {
            let item = writes.components[i];
            if item.slot.slot==0 && item.source.slot<block.args.len() && block.args[item.source.slot].kind!=3 {
                self.component(facts,block.args[item.source.slot],item.source,item.slot,false,value);
            }
            i += 1;
        }
        return value;
    }

    // Resolve a callee's parameter positions in this caller. The set
    // includes all possible publications even if the call later unwinds.
    pub fn forward(self, body: Builder, facts: Array<Fact>, seeds: Array<Fact>, block: Block,
                   effects: Fact, var result: Fact) {
        var i: usize = 0;
        let first: usize = if block.op==20 {1} else {0};
        while i<effects.components.len() {
            let item = effects.components[i];
            i += 1;
            if item.slot.slot+first>=block.args.len() || item.source.slot+first>=block.args.len() { continue; }
            let argument = block.args[item.slot.slot+first];
            if argument.kind!=2 { continue; }
            let destinations = self.capture(facts,argument,false,true);
            var targets = Fact.new(false);
            var j: usize = 0;
            while j<destinations.origins.len() {
                let root = destinations.origins[j];
                var p: usize = 0;
                while p<body.parameters.len() && body.parameters[p]!=root.slot { p += 1; }
                if p<body.parameters.len() && seeds[p].components.len()!=0 {
                    var path = copy_place(root);
                    extend(path,item.slot,0);
                    targets.add(path);
                }
                j += 1;
            }
            if targets.origins.len()==0 { continue; }
            let source = block.args[item.source.slot+first];
            if source.kind==3 { continue; }
            var payload = Fact.new(false);
            self.component(facts,source,item.source,Node.new(2,block.span),true,payload);
            publish(body,targets,payload,result);
        }
    }

    pub fn operation(self, facts: Array<Fact>, block: Block, body: Builder, summaries: Array<Fact>, writing: bool): Fact {
        let op = block.op;
        if op==17 {
            let owner = self.capture(facts,block.args[0],true,writing);
            var result = Fact.new(true);
            let root = Node.new(2,block.span);
            var i: usize = 0;
            while i<owner.origins.len() { result.bind(root,owner.origins[i]); i += 1; }
            return result;
        }
        if op==18 || op==2 {
            let path = block.args[0];
            var value = Fact.new(op==2);
            let indirect = path.children.len()>0 && path.children[0].kind==1;
            value.copy_components(facts[self.slots[path.slot]],path,if indirect {1} else {0});
            if op==2 { return value; }
            var result = Fact.new(false);
            result.readonly = true;
            var i: usize = 0;
            while i<value.components.len() {
                if value.components[i].slot.children.len()==0 { result.add(value.components[i].source); }
                i += 1;
            }
            return result;
        }
        if op==9 || op==10 {
            var result = Fact.new(true);
            let key = body.locals[block.target.slot].ty;
            let array = key.len()>0 && key.at(0)==123;
            var i: usize = 0;
            while i<block.args.len() {
                if block.args[i].kind==1 {
                    let child = facts[self.slots[block.args[i].slot]];
                    var j: usize = 0;
                    while j<child.components.len() {
                        var path = Node.new(2,block.span);
                        if op==10 {
                            var variant = Node.new(3,block.span);
                            variant.slot = block.slot;
                            path.children.push(variant);
                        }
                        var field = Node.new(if array {5} else {2},block.span);
                        field.slot = i;
                        path.children.push(field);
                        extend(path,child.components[j].slot,0);
                        result.bind(path,child.components[j].source);
                        j += 1;
                    }
                }
                i += 1;
            }
            return result;
        }
        if op==3 { return self.read(facts,block.args[0],body,false); }
        if op==1 || op==15 { return self.read(facts,block.args[0],body,true); }
        if op==4 {
            return self.capture(facts,block.args[0],(body.locals[block.target.slot].flags & 3)==1,writing);
        }
        if op==16 {
            var result = self.read(facts,block.args[0],body,true);
            result.readonly = block.slot==1;
            return result;
        }
        if op==8 || (op==20 && block.name.len()!=0) {
            // The first operand of an indirect call holds the callee.
            // Exported origins only number the declared parameters.
            let offset: usize = if op==20 {1} else {0};
            var targets = crate.flow.Callees.new(block);
            var result = Fact.new(false);
            while targets.more {
                let target = targets.next(block);
                let summary = summaries[target];
                result.owned = result.owned || summary.owned;
                result.readonly = result.readonly || summary.readonly;
                var i: usize = 0;
                while i<summary.origins.len() {
                    let origin = summary.origins[i];
                    if origin.slot+offset<block.args.len() {
                        let value = self.read(facts,block.args[origin.slot+offset],body,true);
                        result.merge(value.projected(origin,0));
                    }
                    i += 1;
                }
                i = 0;
                while i<summary.components.len() {
                    let part = summary.components[i];
                    let index = part.source.slot+offset;
                    if index<block.args.len() && block.args[index].kind!=3 {
                        self.component(facts,block.args[index],part.source,part.slot,writing,result);
                    }
                    i += 1;
                }
            }
            return result;
        }
        return Fact.new(true);
    }
}

fn save(var facts: Array<Fact>, fact: Fact): usize {
    if !fact.readonly && fact.origins.len()==0 && fact.components.len()==0 { return if fact.owned {1} else {0}; }
    let id = facts.len();
    facts.push(fact);
    return id;
}

fn merged(var facts: Array<Fact>, left: usize, right: usize): usize {
    if left==right || right==0 { return left; }
    if left==0 { return right; }
    var result = Fact.new(false);
    result.merge(facts[left]);
    result.merge(facts[right]);
    if result.same(facts[left]) { return left; }
    if result.same(facts[right]) { return right; }
    return save(facts,result);
}

fn visit(var states: Array<State>, var facts: Array<Fact>, var queue: Array<usize>, output: Array<usize>, target: usize) {
    var next = State.new();
    next.seen = true;
    if !states[target].seen { next.slots = output.copy(); }
    else {
        var changed = false;
        var i: usize = 0;
        while i<output.len() {
            let old = states[target].slots[i];
            let value = merged(facts,old,output[i]);
            if value!=old { changed = true; }
            next.slots.push(value);
            i += 1;
        }
        if !changed { return; }
    }
    states[target] = next;
    queue.push(target);
}

fn analyze(body: Builder, summaries: Array<Fact>, seeds: Array<Fact>, previous: Array<Fact>, writing: bool): Fact {
    var states: Array<State> = [];
    var facts: Array<Fact> = [];
    facts.push(Fact.new(false));
    facts.push(Fact.new(true));
    var initial = State.new();
    initial.seen = true;
    while initial.slots.len()<body.locals.len() { initial.slots.push(0); }
    var i: usize = 0;
    while i<body.parameters.len() {
        let id = body.parameters[i];
        if seeds.len()!=0 {
            var seed = Fact.new(false);
            seed.merge(seeds[i]);
            initial.slots[id] = save(facts,seed);
        } else if (body.locals[id].flags & 3)==0 { initial.slots[id] = 1; }
        i += 1;
    }
    states.push(initial);
    while states.len()<body.blocks.len() { states.push(State.new()); }
    var result = Fact.new(false);
    var queue: Array<usize> = [0];
    i = 0;
    while i<queue.len() {
        let id = queue[i];
        let block = body.blocks[id];
        if block.kind==2 {
            if !writing { result.merge(states[id].read(facts,block.target,body,true)); }
        } else if block.kind>=3 {
            var output = states[id].slots.copy();
            if block.kind==7 && block.op==8 && block.slot<previous.len() &&
               previous[block.slot].components.len()!=0 && block.args.len()!=0 &&
               block.args[0].kind==2 && block.args[0].children.len()==0 {
                let local = block.args[0].slot;
                if body.locals[local].layout!=0 && (body.locals[local].flags & 3)==0 {
                    let value = states[id].initialized(facts,block,previous[block.slot]);
                    output[local] = save(facts,value);
                }
            }
            if writing && block.kind==7 && (block.op==8 || block.op==20) {
                var callees = crate.flow.Callees.new(block);
                while callees.more {
                    let callee = callees.next(block);
                    if callee<previous.len() && previous[callee].components.len()!=0 {
                        states[id].forward(body,facts,seeds,block,previous[callee],result);
                    }
                }
            }
            if block.kind==7 && block.target.children.len()==0 {
                let value = if writing && block.op==12 {states[id].capture(facts,block.args[0],false,true)}
                    else {states[id].operation(facts,block,body,summaries,writing)};
                output[block.target.slot] = save(facts,value);
            } else if writing && block.kind==7 && block.target.children[0].kind==1 && block.op==1 {
                let value = states[id].operation(facts,block,body,summaries,writing);
                if value.components.len()!=0 {
                    let targets = states[id].borrow(facts,block.target,false);
                    publish(body,targets,value,result);
                }
            } else if block.kind==7 && block.target.children[0].kind!=1 && block.op==1 {
                let value = states[id].operation(facts,block,body,summaries,writing);
                let old = output[block.target.slot];
                if value.components.len()!=0 || facts[old].components.len()!=0 {
                    let replacement = states[id].replace(facts,block.target,value);
                    output[block.target.slot] = save(facts,replacement);
                }
            }
            visit(states,facts,queue,output,block.next);
            if block.kind==4 || block.kind==6 { visit(states,facts,queue,output,block.other); }
        }
        i += 1;
    }
    if writing { return result; }
    return result.external(body);
}

pub class Failure {
    pub function: usize;
    pub message: String;
    pub local: usize;
    pub write: bool;
    new(id: usize, message: str, local: usize) {
        self.function = id;
        self.message = String.new(message);
        self.local = local;
        self.write = false;
    }
}

pub fn infer(bodies: Array<Builder>, edges: Edges, types: crate.nominals.Registry, var facts: Array<Fact>, var errors: Array<Failure>) {
    var sweep = Sweep.new(edges);
    // An initializer publishes through its receiver. Its caller may return
    // that object by value, so solve the two facts in the same SCC order.
    var effects: Array<Fact> = [];
    while effects.len()<bodies.len() { effects.push(Fact.new(false)); }
    while facts.len()<bodies.len() { facts.push(Fact.new(false)); }
    while sweep.component(edges) {
        var round: usize = 0;
        while sweep.work.len()>0 {
            if round==512 {
                errors.push(Failure.new(sweep.root,"recursive result provenance exceeds the supported analysis limit",bodies[sweep.root].locals.len()));
                return;
            }
            var changed: Array<usize> = [];
            var updates: Array<Fact> = [];
            var writes: Array<Fact> = [];
            var i: usize = 0;
            while i<sweep.work.len() {
                let id = sweep.work[i];
                let seeds = parameter_loans(bodies[id],types);
                let body = bodies[id];
                let next = analyze(body,facts,seeds,effects,false);
                var p: usize = 0;
                while p<seeds.len() && (seeds[p].components.len()==0 ||
                      (body.locals[body.parameters[p]].flags & 3)!=2) { p += 1; }
                let publication = if p<seeds.len() {analyze(body,facts,seeds,effects,true)} else {Fact.new(false)};
                if !facts[id].same(next) || !effects[id].same(publication) {
                    changed.push(id);
                    updates.push(next);
                    writes.push(publication);
                }
                i += 1;
            }
            while updates.len()>0 {
                let id = changed[updates.len()-1];
                match writes.pop() {
                    Option.Some(effect)=>{ effects[id] = effect; },
                    Option.None=>{ assert(false); },
                };
                match updates.pop() {
                    Option.Some(next)=>{ facts[id] = next; },
                    Option.None=>{ assert(false); },
                };
            }
            sweep.end_round(changed);
            round += 1;
        }
    }
    var i: usize = 0;
    while i<facts.len() {
        let body = bodies[i];
        if facts[i].owned && facts[i].origins.len()!=0 {
            errors.push(Failure.new(i,"one entry cannot return both an owned value and a borrowed value",body.locals.len()));
            return;
        }
        var j: usize = 0;
        while j<facts[i].origins.len() {
            let path = facts[i].origins[j];
            let index = path.slot;
            var external = false;
            var k: usize = 0;
            while k<path.children.len() {
                if path.children[k].kind==1 { external = true; }
                k += 1;
            }
            if index>=body.parameters.len() || (!external && (body.locals[body.parameters[index]].flags & 3)==0) {
                let local = if index>=body.parameters.len() {index-body.parameters.len()} else {body.parameters[index]};
                errors.push(Failure.new(i,"returned borrow depends on an owner destroyed by this function",local));
                return;
            }
            j += 1;
        }
        i += 1;
    }
}

// A wrapper may own its memory but still depend on a caller's storage.
// Validate component origins only after ordinary result loans converge.
pub fn check_storage(bodies: Array<Builder>, facts: Array<Fact>, var errors: Array<Failure>) {
    var i: usize = 0;
    while i<facts.len() {
        let body = bodies[i];
        var j: usize = 0;
        while facts[i].origins.len()==0 && j<facts[i].components.len() {
            let path = facts[i].components[j].source;
            let index = path.slot;
            var external = false;
            var k: usize = 0;
            while k<path.children.len() {
                if path.children[k].kind==1 { external = true; }
                k += 1;
            }
            if index>=body.parameters.len() || (!external && (body.locals[body.parameters[index]].flags & 3)==0) {
                let local = if index>=body.parameters.len() {index-body.parameters.len()} else {body.parameters[index]};
                errors.push(Failure.new(i,"returned aggregate contains a borrow of an owner destroyed by this function",local));
                return;
            }
            j += 1;
        }
        i += 1;
    }
}

// Preserve the lifetime of an input descriptor independently from that
// of its wrapper. The symbolic dereference denotes the external owner.
fn seed_components(types: crate.nominals.Registry, key: String, layout: usize,
                   path: Node, local: usize, var seed: Fact) {
    if path.children.len()>32 { return; }
    let reference = types.referent(key);
    if reference<types.descriptors.len() {
        var source = copy_place(path);
        source.slot = local;
        source.children.push(Node.new(1,path.span));
        seed.bind(path,source);
        return;
    }
    let product = types.shape(key);
    if product<types.products.len() {
        let shape = types.products[product];
        var i: usize = 0;
        while i<shape.length {
            let field: usize = if shape.array {0} else {i};
            var part = Node.new(if shape.array {5} else {2},path.span);
            part.slot = i;
            var nested = copy_place(path);
            nested.children.push(part);
            let start = seed.components.len();
            seed_components(types,shape.fields[field].name,0,nested,local,seed);
            if shape.array && seed.components.len()==start { break; }
            i += 1;
        }
        return;
    }
    let owner = types.find(key);
    if layout==0 || owner==types.instances.len() { return; }
    var i: usize = 0;
    while i<types.instances[owner].fields.len() {
        let ty = types.field_type(owner,layout,i);
        var field = Node.new(if types.instances[owner].handle {2} else {3},path.span);
        field.slot = i;
        var nested = copy_place(path);
        nested.children.push(field);
        seed_components(types,ty,types.inner(layout,i),nested,local,seed);
        i += 1;
    }
}

fn expand_write(slot: Node, origin: Node, var result: Fact) {
    var i: usize = 0;
    while i<slot.children.len() {
        if slot.children[i].kind==6 {
            var j: usize = 0;
            while j<slot.children[i].slot {
                var place = copy_place(slot);
                place.children[i].kind = 5;
                place.children[i].slot = j;
                expand_write(place,origin,result);
                j += 1;
            }
            return;
        }
        i += 1;
    }
    i = 0;
    while i<origin.children.len() {
        if origin.children[i].kind==6 {
            var j: usize = 0;
            while j<origin.children[i].slot {
                var source = copy_place(origin);
                source.children[i].kind = 5;
                source.children[i].slot = j;
                expand_write(slot,source,result);
                j += 1;
            }
            return;
        }
        i += 1;
    }
    if prefix(slot,origin) && origin.children.len()==slot.children.len()+1 &&
       origin.children[slot.children.len()].kind==1 { return; }
    result.bind(slot,origin);
}

// Capture the union of published components, including writes overwritten
// before the function returns. A panic may expose an intermediate state.
fn publish(body: Builder, destinations: Fact, value: Fact, var result: Fact) {
    var i: usize = 0;
    while i<destinations.origins.len() {
        let target = exported(destinations.origins[i],body);
        if target.slot<body.parameters.len() && (body.locals[body.parameters[target.slot]].flags & 3)==2 {
            var j: usize = 0;
            while j<value.components.len() {
                let part = value.components[j];
                var slot = copy_place(target);
                extend(slot,part.slot,0);
                var writable = slot.children.len()!=0;
                var k: usize = 0;
                while k<slot.children.len() {
                    if slot.children[k].kind==1 { writable = false; }
                    k += 1;
                }
                let origin = exported(part.source,body);
                if writable { expand_write(slot,origin,result); }
                j += 1;
            }
        }
        i += 1;
    }
}

pub fn parameter_loans(body: Builder, types: crate.nominals.Registry): Array<Fact> {
    var seeds: Array<Fact> = [];
    var j: usize = 0;
    while j<body.parameters.len() {
        let local = body.parameters[j];
        let parameter = body.locals[local];
        var seed = Fact.new((parameter.flags & 3)==0);
        let path = Node.new(2,parameter.span);
        seed_components(types,parameter.ty,parameter.layout,path,local,seed);
        seeds.push(seed);
        j += 1;
    }
    return seeds;
}

fn write_round(bodies: Array<Builder>, types: crate.nominals.Registry, summaries: Array<Fact>,
               previous: Array<Fact>, var writes: Array<Fact>, var errors: Array<Failure>) {
    var i: usize = 0;
    while i<bodies.len() {
        let body = bodies[i];
        var j: usize = 0;
        while j<body.parameters.len() {
            if (body.locals[body.parameters[j]].flags & 3)==2 { break; }
            j += 1;
        }
        var b: usize = 0;
        while b<body.blocks.len() {
            let block = body.blocks[b];
            if block.kind==7 && block.op==1 && block.target.children.len()!=0 &&
               block.target.children[0].kind==1 { break; }
            if block.kind==7 && (block.op==8 || block.op==20) {
                var callees = crate.flow.Callees.new(block);
                var published = false;
                while callees.more {
                    let callee = callees.next(block);
                    if callee<previous.len() && previous[callee].components.len()!=0 { published = true; }
                }
                if published { break; }
            }
            b += 1;
        }
        if j==body.parameters.len() || b==body.blocks.len() {
            writes.push(Fact.new(false));
            i += 1;
            continue;
        }
        let parameters = parameter_loans(body,types);
        let changes = analyze(body,summaries,parameters,previous,true);
        j = 0;
        while j<changes.components.len() {
            let source = changes.components[j].source;
            let index = source.slot;
            var external = false;
            var k: usize = 0;
            while k<source.children.len() {
                if source.children[k].kind==1 { external = true; }
                k += 1;
            }
            if index>=body.parameters.len() || (!external && (body.locals[body.parameters[index]].flags & 3)==0) {
                let local = if index>=body.parameters.len() {index-body.parameters.len()} else {body.parameters[index]};
                var issue = Failure.new(i,"mutable parameter storage contains a borrow of an owner destroyed by this function",local);
                issue.write = true;
                errors.push(issue);
                return;
            }
            j += 1;
        }
        writes.push(changes);
        i += 1;
    }
}

// Hold signatures and graph IDs fixed during this subpass. Rebuild the
// complete fact vector from the preceding round, never from a mixture of
// two rounds. Limit feedback separately from the result-loan graph sweep.
pub fn infer_writes(bodies: Array<Builder>, types: crate.nominals.Registry, summaries: Array<Fact>,
                    var writes: Array<Fact>, var errors: Array<Failure>, repeat: bool, limit: usize) {
    var previous: Array<Fact> = [];
    var round: usize = 0;
    while round<limit {
        var next: Array<Fact> = [];
        write_round(bodies,types,summaries,previous,next,errors);
        if errors.len()!=0 { return; }
        var stable = true;
        var i: usize = 0;
        while i<next.len() {
            if previous.len()==0 {
                if next[i].components.len()!=0 { stable = false; }
            } else if !previous[i].same(next[i]) { stable = false; }
            i += 1;
        }
        if stable || !repeat {
            i = 0;
            while i<next.len() {
                var item = Fact.new(false);
                item.merge(next[i]);
                writes.push(item);
                i += 1;
            }
            return;
        }
        previous = next;
        round += 1;
    }
    errors.push(Failure.new(0,"result contracts did not converge",bodies[0].locals.len()));
}

pub fn diagnostic(functions: Array<Node>, graphs: Array<Builder>, issue: Failure, first: crate.source.Span): crate.diagnostic.Diagnostic {
    let code = if issue.write {"E0396"} else {"E0395"};
    let start = if issue.message.equals(String.new("result contracts did not converge")) {crate.loader.site(first)}
        else {crate.loader.site(functions[issue.function].span)};
    var error = crate.diagnostic.Diagnostic.new(code,crate.expressions.copy_name(issue.message),start);
    let body = graphs[issue.function];
    if issue.local<body.locals.len() {
        let span = crate.loader.site(body.locals[issue.local].span);
        let note = if issue.write {String.new("this owner cannot outlive the caller's storage")}
            else {String.new("this owner ends its lifetime when the function exits")};
        error.notes.push(crate.diagnostic.DiagnosticNote.new(span,note));
    }
    return error;
}
