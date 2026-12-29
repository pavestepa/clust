// Definite initialization is independent of alias permission. Whole-local
// facts are bitsets. Projected writes retain their order so a newer field
// overrides its parent without losing a disjoint sibling's state.
use crate.hir.{Node,copy_place};
use crate.flow.{Builder,Block};
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use core.string.String;

fn covers(a: Node, b: Node): bool {
    if a.slot!=b.slot || a.children.len()>b.children.len() { return false; }
    var i: usize = 0;
    while i<a.children.len() {
        if a.children[i].kind!=b.children[i].kind || a.children[i].slot!=b.children[i].slot { return false; }
        i += 1;
    }
    return true;
}

pub fn overlaps(a: Node, b: Node): bool {
    if a.slot!=b.slot { return false; }
    var i: usize = 0;
    while i<a.children.len() && i<b.children.len() {
        let x = a.children[i].kind;
        let y = b.children[i].kind;
        if x!=y || a.children[i].slot!=b.children[i].slot {
            if x==y && (x==2 || x==5) { return false; }
            if x<4 || y<4 { return true; }
        }
        i += 1;
    }
    while i<a.children.len() {
        if a.children[i].kind==1 { return false; }
        i += 1;
    }
    while i<b.children.len() {
        if b.children[i].kind==1 { return false; }
        i += 1;
    }
    return true;
}

fn before(a: Node, b: Node): bool {
    if a.children.len()!=b.children.len() { return a.children.len()<b.children.len(); }
    if a.slot!=b.slot { return a.slot<b.slot; }
    var i: usize = 0;
    while i<a.children.len() {
        if a.children[i].kind!=b.children[i].kind { return a.children[i].kind<b.children[i].kind; }
        if a.children[i].slot!=b.children[i].slot { return a.children[i].slot<b.children[i].slot; }
        i += 1;
    }
    return false;
}

fn indirect(place: Node): bool {
    return place.children.len()!=0 && place.children[0].kind==1;
}

// A read through a descriptor requires the descriptor itself. Its external
// target belongs to another frame and is checked through the loan origin.
fn register(place: Node, var paths: Array<Node>) {
    if place.kind!=2 || place.children.len()==0 || indirect(place) { return; }
    var path = copy_place(place);
    while path.children.len()!=0 {
        var i: usize = 0;
        while i<paths.len() && before(paths[i],path) { i += 1; }
        if i<paths.len() && !before(path,paths[i]) { break; }
        paths.push(copy_place(path));
        var end = paths.len()-1;
        while end>i {
            let previous = copy_place(paths[end-1]);
            paths[end] = previous;
            end -= 1;
        }
        paths[i] = copy_place(path);
        path.children.pop();
    }
}

fn index(paths: Array<Node>, place: Node): usize {
    var i: usize = 0;
    while i<paths.len() && (paths[i].children.len()!=place.children.len() || !covers(paths[i],place)) { i += 1; }
    assert(i<paths.len());
    return i;
}

fn bit(id: usize): u64 {
    let one: u64 = 1;
    return one << (id % 64);
}

class State {
    pub seen: bool;
    initialized: Array<u64>;
    uncertain: Array<u64>;
    // Event order is increasing. The low two bits hold the status
    // (absent, initialized, or uncertain). The rest is the path index.
    events: Array<usize>;
    new(seen: bool) {
        self.seen = seen;
        let initialized: Array<u64> = [];
        let uncertain: Array<u64> = [];
        let events: Array<usize> = [];
        self.initialized = initialized;
        self.uncertain = uncertain;
        self.events = events;
    }

    pub fn begin(var self, body: Builder) {
        let words = (body.locals.len()+63)/64;
        while self.initialized.len()<words {
            self.initialized.push(0);
            self.uncertain.push(0);
        }
        var i: usize = 0;
        while i<body.parameters.len() {
            self.root(body.parameters[i],1);
            i += 1;
        }
    }

    fn root(var self, id: usize, mode: usize) {
        let word = id/64;
        let flag = bit(id);
        let yes = self.initialized[word] & !flag;
        let maybe = self.uncertain[word] & !flag;
        self.initialized[word] = if mode==1 {yes | flag} else {yes};
        self.uncertain[word] = if mode==2 {maybe | flag} else {maybe};
    }

    fn base(self, id: usize): usize {
        if (self.uncertain[id/64] & bit(id))!=0 { return 2; }
        if (self.initialized[id/64] & bit(id))!=0 { return 1; }
        return 0;
    }

    pub fn status(self, paths: Array<Node>, place: Node): usize {
        let whole = place.children.len()==0 || indirect(place);
        var mode = self.base(place.slot);
        var newer: usize = 0;
        var i = self.events.len();
        while i>0 {
            i -= 1;
            let event = self.events[i];
            let path = paths[event/4];
            if path.slot==place.slot {
                if !whole && covers(path,place) { mode = event % 4; break; }
                if whole || overlaps(path,place) {
                    let one: usize = 1;
                    newer = newer | (one << (event % 4));
                }
            }
        }
        let one: usize = 1;
        if (newer & !(one << mode))!=0 { return 2; }
        return mode;
    }

    fn write(var self, paths: Array<Node>, id: usize, path: usize, mode: usize) {
        var i: usize = 0;
        var keep: usize = 0;
        while i<self.events.len() {
            let event = self.events[i];
            let old = event/4;
            if paths[old].slot!=id || (path<paths.len() && !covers(paths[path],paths[old])) {
                self.events[keep] = event;
                keep += 1;
            }
            i += 1;
        }
        while self.events.len()>keep { self.events.pop(); }
        if path==paths.len() { self.root(id,mode); }
        else { self.events.push(path*4+mode); }
    }

    fn update(var self, paths: Array<Node>, place: Node, mode: usize) {
        if indirect(place) { return; }
        let path = if place.children.len()==0 { paths.len() } else {index(paths,place)};
        self.write(paths,place.slot,path,mode);
    }

    pub fn advance(self, paths: Array<Node>, block: Block, flags: Array<u8>, success: bool): State {
        var next = State.new(true);
        next.initialized = self.initialized.copy();
        next.uncertain = self.uncertain.copy();
        next.events = self.events.copy();
        var i: usize = 0;
        if block.kind==5 {
            while i<block.ends.len() {
                next.write(paths,block.ends[i],paths.len(),0);
                i += 1;
            }
        } else if block.kind==7 {
            let op = block.op;
            if success && op==3 { next.update(paths,block.args[0],0); }
            if crate.exits.consumes(block,success) {
                i = if op==20 {1} else {0};
                while i<block.args.len() {
                    let value = block.args[i];
                    if value.kind==1 && (flags[value.slot] & 6)==4 { next.write(paths,value.slot,paths.len(),0); }
                    i += 1;
                }
            }
            if success { next.update(paths,block.target,1); }
        }
        return next;
    }

    pub fn join(self, paths: Array<Node>, other: State): State {
        var result = State.new(true);
        var i: usize = 0;
        while i<self.initialized.len() {
            result.initialized.push(self.initialized[i] & other.initialized[i]);
            result.uncertain.push(self.uncertain[i] | other.uncertain[i] | (self.initialized[i] ^ other.initialized[i]));
            i += 1;
        }
        if self.events.len()==0 && other.events.len()==0 { return result; }
        // Prefixes precede descendants. Recreate an explicit child fact
        // even if its parent is uncertain at a control-flow merge.
        i = 0;
        while i<paths.len() {
            let id = paths[i].slot;
            let a = self.status(paths,paths[i]);
            let b = other.status(paths,paths[i]);
            let mode: usize = if a==b {a} else {2};
            if paths[i].children.len()==1 {
                let one = self.whole(paths,id);
                let two = other.whole(paths,id);
                result.root(id,if one==two {one} else {2});
            }
            result.events.push(i*4+mode);
            i += 1;
        }
        return result;
    }

    fn whole(self, paths: Array<Node>, id: usize): usize {
        let mode = self.base(id);
        var i: usize = 0;
        while i<self.events.len() {
            let event = self.events[i];
            if paths[event/4].slot==id && event%4!=mode { return 2; }
            i += 1;
        }
        return mode;
    }

    pub fn same(self, other: State, paths: Array<Node>): bool {
        var i: usize = 0;
        if self.events.len()==0 && other.events.len()==0 {
            while i<self.initialized.len() {
                if self.initialized[i]!=other.initialized[i] || self.uncertain[i]!=other.uncertain[i] { return false; }
                i += 1;
            }
            return true;
        }
        while i<self.initialized.len()*64 {
            if self.whole(paths,i)!=other.whole(paths,i) { return false; }
            i += 1;
        }
        i = 0;
        while i<paths.len() {
            if self.status(paths,paths[i])!=other.status(paths,paths[i]) { return false; }
            i += 1;
        }
        return true;
    }
}

fn visit(var states: Array<State>, var work: Array<usize>, id: usize, target: usize,
         body: Builder, paths: Array<Node>, flags: Array<u8>) {
    let edge = body.blocks[target];
    if edge.kind<2 || (edge.kind==5 && body.blocks[edge.next].kind<2) { return; }
    let next = states[id].advance(paths,body.blocks[id],flags,body.blocks[id].next==target);
    if !states[target].seen {
        states[target] = next;
        work.push(target);
    } else {
        let joined = states[target].join(paths,next);
        if !states[target].same(joined,paths) {
            states[target] = joined;
            work.push(target);
        }
    }
}

fn read(state: State, paths: Array<Node>, id: usize, place: Node, var errors: Array<Node>) {
    if place.kind!=1 && place.kind!=2 { return; }
    if state.status(paths,place)!=1 {
        var result = copy_place(place);
        result.kind = 2;
        if indirect(place) { result.children.clear(); }
        result.parameter = id;
        errors.push(result);
    }
}

fn indices(state: State, paths: Array<Node>, id: usize, place: Node, var errors: Array<Node>) {
    var i: usize = 0;
    while i<place.children.len() {
        let part = place.children[i];
        if part.kind==4 {
            var index = Node.new(2,place.span);
            index.slot = part.slot;
            read(state,paths,id,index,errors);
        }
        i += 1;
    }
}

pub fn check(body: Builder, types: Registry, items: Array<ModuleDecl>, var errors: Array<Node>) {
    let watched: Array<usize> = [];
    let waits: Array<bool> = [];
    let result = check_cleanup(body,types,items,watched,waits,errors);
}

// Only initialized owners (including uncertain joins) can run cleanup.
// Use the same move and storage-end facts as definite initialization, so
// a later construction or a completed scope cannot retain a dead pointer.
pub fn check_cleanup(body: Builder, types: Registry, items: Array<ModuleDecl>, watched: Array<usize>,
                     waits: Array<bool>, var errors: Array<Node>): usize {
    var paths: Array<Node> = [];
    var flags: Array<u8> = [];
    var i: usize = 0;
    while i<body.locals.len() {
        let info = crate.reachability.properties(body.locals[i].ty,types,items);
        flags.push(if (body.locals[i].flags & 3)!=0 {info | 2} else {info});
        i += 1;
    }
    var states: Array<State> = [];
    i = 0;
    while i<body.blocks.len() {
        var entry = State.new(i==body.entry);
        if i==body.entry { entry.begin(body); }
        states.push(entry);
        let block = body.blocks[i];
        if block.kind==7 { register(block.target,paths); }
        var a: usize = 0;
        while a<block.args.len() { register(block.args[a],paths); a += 1; }
        i += 1;
    }
    var work: Array<usize> = [body.entry];
    i = 0;
    while i<work.len() {
        let id = work[i];
        let block = body.blocks[id];
        if block.kind>=3 { visit(states,work,id,block.next,body,paths,flags); }
        if block.kind==4 || block.kind>=6 { visit(states,work,id,block.other,body,paths,flags); }
        i += 1;
    }
    i = 0;
    while i<body.blocks.len() {
        if states[i].seen {
            let block = body.blocks[i];
            if block.kind==2 || block.kind==4 { read(states[i],paths,i,block.target,errors); }
            var a: usize = 0;
            while a<block.args.len() { read(states[i],paths,i,block.args[a],errors); a += 1; }
            a = 0;
            while a<block.args.len() { indices(states[i],paths,i,block.args[a],errors); a += 1; }
            indices(states[i],paths,i,block.target,errors);
            if watched.len()!=0 && waits[i] {
                var j: usize = 0;
                while j<watched.len() {
                    var owner = Node.new(2,block.span);
                    owner.slot = watched[j];
                    if states[i].status(paths,owner)!=0 { return i; }
                    j += 1;
                }
            }
        }
        i += 1;
    }
    return body.blocks.len();
}
