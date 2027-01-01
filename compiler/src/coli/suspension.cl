// Verification facts are indexed by the final pruned graph. They remain
// separate from provisional graphs that may be discarded during feedback.
use core.string.String;
use crate.flow.{Builder,Block,Callees};
use crate.hir.Node;
use crate.loader.site;
use crate.source.Span;
use crate.diagnostic.Diagnostic;
use crate.returns.Fact;
use crate.modules.ModuleDecl;
use crate.nominals.Registry;

pub class Guard {
    pub function: usize;
    pub call: usize;
    pub first: usize;
    pub second: usize;
    pub left: Node;
    pub right: Node;
    new(function: usize, call: usize, first: usize, second: usize, left: Node, right: Node) {
        self.function = function;
        self.call = call;
        self.first = first;
        self.second = second;
        self.left = crate.hir.copy_place(left);
        self.right = crate.hir.copy_place(right);
    }
}

pub class Frame {
    pub function: usize;
    pub block: usize;
    pub retained: Array<u64>;
    new(function: usize, block: usize, retained: Array<u64>) {
        self.function = function;
        self.block = block;
        self.retained = retained;
    }
}

pub class Evidence {
    pub guards: Array<Guard>;
    pub frames: Array<Frame>;
    new() {
        let guards: Array<Guard> = [];
        let frames: Array<Frame> = [];
        self.guards = guards;
        self.frames = frames;
    }
}

pub fn exports(var functions: Array<Node>, symbols: Array<crate.adapters.Symbol>) {
    var i: usize = 0;
    while i<symbols.len() {
        if symbols[i].is_export {
            var j: usize = 0;
            while j<functions.len() {
                if functions[j].name.equals(symbols[i].name) { functions[j].bits = 1; }
                j += 1;
            }
        }
        i += 1;
    }
}

fn reachable(functions: Array<Node>, graphs: Array<Builder>): Array<bool> {
    var work: Array<usize> = [];
    var seen: Array<bool> = [];
    var i: usize = 0;
    while i<functions.len() {
        let name = functions[i].name;
        let root = functions[i].bits!=0 || name.equals(String.new("main")) ||
            crate.construction_state.method(name,String.new("$drop"));
        seen.push(root);
        if root { work.push(i); }
        i += 1;
    }
    i = 0;
    while i<work.len() {
        let body = graphs[work[i]];
        var j: usize = 0;
        while j<body.blocks.len() {
            let block = body.blocks[j];
            if block.kind==7 {
                var targets = Callees.new(block);
                while targets.more {
                    let target = targets.next(block);
                    if !seen[target] { seen[target] = true; work.push(target); }
                }
            }
            j += 1;
        }
        i += 1;
    }
    return seen;
}

fn fail(span: Span, message: str, var errors: Array<Diagnostic>) {
    errors.push(Diagnostic.new("E0950",String.new(message),site(span)));
}

pub fn suspends(block: Block, effects: Array<bool>): bool {
    if crate.flow.waits(block) { return true; }
    var targets = Callees.new(block);
    while targets.more {
        if effects[targets.next(block)] { return true; }
    }
    return false;
}

// Inspect source payloads, including recursive class graphs. Owned vector
// storage and the bundled File's stream are implementation handles. A
// vector's element type can still expose an unretained application pointer.
pub fn contains_raw(key: String, types: Registry, items: Array<ModuleDecl>, var visited: Array<usize>): bool {
    return raw_path(key,types,items,false,visited);
}

// A destructor can observe its fields after their last explicit read.
// Include the search mode in the cycle key so recursive owners reached
// from a destructor can be inspected again under the stronger obligation.
fn raw_path(key: String, types: Registry, items: Array<ModuleDecl>, need_drop: bool, var visited: Array<usize>): bool {
    if crate.io_calls.pointer(key) || crate.io_calls.callback(key) { return !need_drop; }
    if crate.io_calls.scalar(key) || key.equals(String.new("$core_file")) || key.equals(String.new("$core_string")) { return false; }
    let shape = types.shape(key);
    var i: usize = 0;
    if shape<types.products.len() {
        while i<types.products[shape].fields.len() {
            if raw_path(types.products[shape].fields[i].name,types,items,need_drop,visited) { return true; }
            i += 1;
        }
        return false;
    }
    let id = types.find(key);
    let state = id*2 + (if need_drop {1} else {0});
    if id==types.instances.len() || crate.provenance.contains(visited,state) { return false; }
    visited.push(state);
    let instance = types.instances[id];
    let child_drop = need_drop && !crate.cleanup_loans.has_cleanup(instance.declaration,items);
    if items[instance.declaration].name.equals(String.new("$core_vec")) && instance.arguments.len()==1 {
        return raw_path(crate.poly_types.name_of(instance.arguments[0]),types,items,child_drop,visited);
    }
    while i<instance.fields.len() {
        if raw_path(instance.fields[i].name,types,items,child_drop,visited) { return true; }
        i += 1;
    }
    return false;
}

pub fn drop_slots(body: Builder, types: Registry, items: Array<ModuleDecl>): Array<usize> {
    var result: Array<usize> = [];
    var i: usize = 0;
    while i<body.locals.len() {
        let local = body.locals[i];
        if (local.flags & 3)==0 {
            var visited: Array<usize> = [];
            if raw_path(local.ty,types,items,true,visited) { result.push(i); }
        }
        i += 1;
    }
    return result;
}

// Class slots have stable addresses in a pinned continuation. The result
// proof has already excluded references into the completed child frame.
fn frame_class(key: String, layout: usize, types: Registry, items: Array<ModuleDecl>): bool {
    let descriptor = types.referent(key);
    if descriptor<types.descriptors.len() {
        let target = types.find(types.descriptors[descriptor]);
        return target<types.instances.len() && types.instances[target].handle && !types.instances[target].ty.copyable;
    }
    let properties = crate.cleanup_loans.properties(key,layout,types,items);
    if properties==0 { return true; }
    let owner = types.find(key);
    if properties!=1 || owner>=types.instances.len() || !types.instances[owner].handle || types.instances[owner].ty.copyable { return false; }
    var i: usize = 0;
    while i<types.instances[owner].fields.len() {
        if !frame_class(types.field_type(owner,layout,i),types.inner(layout,i),types,items) { return false; }
        i += 1;
    }
    return true;
}

fn task_borrows(body: Builder, summary: Fact, types: Registry, items: Array<ModuleDecl>): bool {
    if summary.origins.len()!=0 || summary.components.len()!=0 || crate.cleanup_loans.properties(body.result,body.layout,types,items)!=0 { return true; }
    var i: usize = 0;
    while i<body.parameters.len() {
        let local = body.locals[body.parameters[i]];
        if (local.flags & 3)!=0 || crate.cleanup_loans.properties(local.ty,local.layout,types,items)!=0 { return true; }
        i += 1;
    }
    return false;
}

fn scoped_transfer(child: Builder, summary: Fact, types: Registry,
                   items: Array<ModuleDecl>): bool {
    if summary.origins.len()!=0 || summary.components.len()!=0 ||
       crate.cleanup_loans.properties(child.result,child.layout,types,items)!=0 { return false; }
    var count: usize = 0;
    var writable = false;
    var i: usize = 0;
    while i<child.parameters.len() {
        let local = child.locals[child.parameters[i]];
        if (local.flags & 3)!=0 {
            let key = types.find(local.ty);
            if key>=types.instances.len() || !types.instances[key].handle || types.instances[key].ty.copyable ||
               !frame_class(local.ty,local.layout,types,items) { return false; }
            count += 1;
            if (local.flags & 3)==2 { writable = true; }
        } else if !crate.shared_calls.scalar(local.ty) { return false; }
        i += 1;
    }
    return count!=0 && (!writable || count==1);
}

fn stable_result(f: Node, summary: Fact, types: Registry): bool {
    if summary.origins.len()==0 { return true; }
    let key = types.find(f.ty);
    if f.name.equals(String.new("main")) || key>=types.instances.len() || !types.instances[key].handle || types.instances[key].ty.copyable { return false; }
    var i: usize = 0;
    while i<summary.origins.len() {
        let path = summary.origins[i];
        var j: usize = 0;
        while j<path.children.len() {
            if path.children[j].kind!=1 && path.children[j].kind!=2 { return false; }
            j += 1;
        }
        i += 1;
    }
    return true;
}

pub fn capture(body: Builder, id: usize, index: usize, live: crate.live.Liveness, types: Registry, items: Array<ModuleDecl>,
               var evidence: Evidence, var errors: Array<Diagnostic>) {
    let block = body.blocks[index];
    if block.target.children.len()!=0 || (block.op!=8 && (body.locals[block.target.slot].flags & 3)!=0) {
        fail(block.span,"unsupported suspension destination or call contract",errors);
        return;
    }
    var retained: Array<u64> = [];
    var word: usize = 0;
    while word<live.words {
        let bits = live.retained(block,word);
        retained.push(bits);
        var slot = word*64;
        while bits!=0 && slot<body.locals.len() && slot<(word+1)*64 {
            if ((bits >> (slot%64)) & 1)!=0 {
                var visited: Array<usize> = [];
                if contains_raw(body.locals[slot].ty,types,items,visited) {
                    fail(block.span,"a raw pointer cannot remain live across suspension yet",errors);
                    return;
                }
            }
            slot += 1;
        }
        word += 1;
    }
    evidence.frames.push(Frame.new(id,index,retained));
}

pub fn check(functions: Array<Node>, graphs: Array<Builder>, summaries: Array<Fact>, effects: Array<bool>,
             types: Registry, items: Array<ModuleDecl>, var evidence: Evidence, var errors: Array<Diagnostic>) {
    var i: usize = 0;
    while i<effects.len() && !effects[i] { i += 1; }
    if i==effects.len() { return; }
    let called = reachable(functions,graphs);
    i = 0;
    while i<graphs.len() {
        let body = graphs[i];
        let f = functions[i];
        if effects[i] && f.bits!=0 { fail(f.span,"C exports cannot suspend",errors); return; }
        var j: usize = 0;
        while j<body.blocks.len() {
            let block = body.blocks[j];
            if block.kind==7 && block.op==19 && task_borrows(graphs[block.slot],summaries[block.slot],types,items) &&
               !scoped_transfer(graphs[block.slot],summaries[block.slot],types,items) {
                fail(block.span,"wait for this task before a conflicting access or leaving the scope",errors);
                return;
            }
            if block.kind==7 && block.op==20 && ((block.name.len()==0 && called[i] &&
               (block.args[0].kind!=1 || !crate.io_calls.callback(body.locals[block.args[0].slot].ty))) || (block.slot==0 && suspends(block,effects))) {
                fail(block.span,"indirect native calls require known targets and an async callable effect for suspending targets",errors);
                return;
            }
            if block.kind==7 && block.op==6 && block.name.equals(String.new("weak_access")) {
                fail(block.span,"weak callback dispatch is not supported in native async programs yet",errors);
                return;
            }
            j += 1;
        }
        if effects[i] {
            var unsupported = !stable_result(f,summaries[i],types) || !frame_class(f.ty,f.layout,types,items) ||
                crate.construction_state.method(f.name,String.new("$drop"));
            j = 0;
            while !unsupported && j<body.locals.len() {
                unsupported = !frame_class(body.locals[j].ty,body.locals[j].layout,types,items);
                j += 1;
            }
            if unsupported {
                fail(f.span,"suspension requires a stable class origin and synchronous cleanup",errors);
                return;
            }
            var live = crate.live.Liveness.new();
            let observations = crate.cleanup_loans.observations(body,types,items);
            live.analyze(body,observations);
            j = 0;
            while j<body.blocks.len() {
                let block = body.blocks[j];
                if block.kind==7 && suspends(block,effects) {
                    if f.flags==0 {
                        fail(block.span,"a suspending call requires an explicit async result on its caller",errors);
                        return;
                    }
                    capture(body,i,j,live,types,items,evidence,errors);
                    if errors.len()!=0 { return; }
                }
                j += 1;
            }
        }
        i += 1;
    }
}
