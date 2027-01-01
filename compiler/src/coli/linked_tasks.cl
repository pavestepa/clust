// A linked task protects the places it can reach until its own wait.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.hir.{Node,copy_place};
use crate.nominals.Registry;
use crate.provenance.{Flow,Origin,contains,compatible};

class Access {
    pub site: usize;
    pub paths: Origin;
    pub writable: bool;
    new(site: usize) {
        self.site = site;
        self.paths = Origin.new();
        self.writable = false;
    }
}

fn reborrow(block: Block): bool {
    return block.kind==7 && (block.op==4 || block.op==12) && block.target.children.len()==0 &&
           block.args[0].children.len()==1 && block.args[0].children[0].kind==1;
}

fn record(arg: Node, aliases: Array<usize>, var fields: Array<usize>): bool {
    if (arg.kind!=1 && arg.kind!=2) || !contains(aliases,arg.slot) { return true; }
    if arg.children.len()<2 || arg.children[0].kind!=1 || arg.children[1].kind!=2 { return false; }
    let field = arg.children[1].slot;
    if !contains(fields,field) { fields.push(field); }
    return true;
}

// Only narrow the contract when every use goes through a known field.
// Passing the entire parameter to another call keeps the whole object.
fn task_fields(child: Builder, param: usize): Array<usize> {
    var aliases: Array<usize> = [];
    aliases.push(param);
    var size: usize = 0;
    while size<aliases.len() {
        size = aliases.len();
        var i: usize = 0;
        while i<child.blocks.len() {
            let block = child.blocks[i];
            if reborrow(block) && contains(aliases,block.args[0].slot) &&
               !contains(aliases,block.target.slot) { aliases.push(block.target.slot); }
            i += 1;
        }
    }
    let whole: Array<usize> = [];
    var fields: Array<usize> = [];
    var i: usize = 0;
    while i<child.blocks.len() {
        let block = child.blocks[i];
        i += 1;
        if block.kind==2 || block.kind==4 || block.kind==6 || (block.kind==7 && block.target.children.len()!=0) {
            if !record(block.target,aliases,fields) { return whole; }
        }
        if block.kind!=7 || reborrow(block) { continue; }
        var j: usize = 0;
        while j<block.args.len() {
            if !record(block.args[j],aliases,fields) { return whole; }
            j += 1;
        }
    }
    return fields;
}

// Follow all alternatives of stored descriptors below the selected paths.
// Origin keeps its entries sorted, so newly inserted paths can precede
// the current entry. Iterate to a fixed point even for cyclic graphs.
fn expand(flow: Flow, pc: usize, var paths: Origin) {
    let row = flow.rows[pc];
    var size: usize = 0;
    while size<paths.places.len() {
        size = paths.places.len();
        var k: usize = 0;
        while k<row.paths.len() {
            var i: usize = 0;
            while i<paths.places.len() && !compatible(paths.places[i],row.paths[k]) { i += 1; }
            if i<paths.places.len() {
                let targets = flow.origins[row.loans[k]].places;
                var j: usize = 0;
                while j<targets.len() { paths.add(targets[j]); j += 1; }
            }
            k += 1;
        }
    }
}

fn external(body: Builder, slot: usize): bool {
    return contains(body.parameters,slot) && ((body.locals[slot].flags & 3)!=0 || body.locals[slot].layout!=0);
}

fn indirect(path: Node): bool {
    var i: usize = 0;
    while i<path.children.len() {
        if path.children[i].kind==1 { return true; }
        i += 1;
    }
    return false;
}

fn overlaps(body: Builder, held: Access, path: Node): bool {
    var i: usize = 0;
    while i<held.paths.places.len() {
        let other = held.paths.places[i];
        if crate.initialize.overlaps(other,path) || (external(body,other.slot) && external(body,path.slot) &&
           (other.slot!=path.slot || indirect(path) || indirect(other))) { return true; }
        i += 1;
    }
    return false;
}

fn intersects(body: Builder, held: Access, paths: Origin): bool {
    var i: usize = 0;
    while i<paths.places.len() {
        if overlaps(body,held,paths.places[i]) { return true; }
        i += 1;
    }
    return false;
}

fn touches(body: Builder, flow: Flow, pc: usize, path: Node, held: Access): bool {
    let local = body.locals[path.slot];
    if (local.flags & 3)==0 && local.layout==0 { return overlaps(body,held,path); }
    var paths = flow.resolve(pc,path);
    if paths.places.len()==0 { return true; }
    expand(flow,pc,paths);
    return intersects(body,held,paths);
}

fn read_only(body: Builder, block: Block, arg: Node): bool {
    if block.op==2 || block.op==11 || block.op==13 { return true; }
    if block.op==4 || block.op==18 { return (body.locals[block.target.slot].flags & 3)==1; }
    return block.op==8 && arg.kind==2 && (body.locals[arg.slot].flags & 3)==1;
}

fn independent(body: Builder, flow: Flow, pc: usize, held: Access, handle: usize,
               sites: Array<usize>, children: Array<Access>): bool {
    let block = body.blocks[pc];
    if block.op==20 || block.op==21 || crate.io_calls.pointer(body.locals[block.target.slot].ty) { return false; }
    if (block.op==5 || block.op==6) && block.name.len()>=4 &&
       block.name.at(0)==114 && block.name.at(1)==97 && block.name.at(2)==119 && block.name.at(3)==95 { return false; }
    if sites[pc]!=0 {
        let other = children[sites[pc]-1];
        if (held.writable || other.writable) && intersects(body,held,other.paths) { return false; }
    }
    var i: usize = 0;
    while i<block.args.len() {
        let arg = block.args[i];
        i += 1;
        if arg.kind!=1 && arg.kind!=2 { continue; }
        if arg.slot==handle || crate.io_calls.pointer(body.locals[arg.slot].ty) { return false; }
        if sites[pc]!=0 && arg.kind==2 { continue; }
        // Forming a root address does not touch the payload. Its consumers
        // are checked at their own program points, including sibling spawns.
        if (block.op==4 || block.op==12) && (arg.children.len()==0 ||
           (arg.children.len()==1 && arg.children[0].kind==1)) { continue; }
        if (held.writable || !read_only(body,block,arg)) && touches(body,flow,pc,arg,held) { return false; }
    }
    return true;
}

// Each publication has a separate CFG walk. A wait on another handle
// keeps the current obligation live, including through branches and moves.
fn verify(body: Builder, flow: Flow, held: Access, sites: Array<usize>, children: Array<Access>, types: Registry, functions: Array<Node>): bool {
    let spawn = body.blocks[held.site];
    var seen: Array<usize> = [];
    while seen.len()<body.blocks.len() { seen.push(0); }
    var queue: Array<usize> = [];
    var handles: Array<usize> = [];
    queue.push(spawn.next);
    handles.push(spawn.target.slot);
    var waited = false;
    var i: usize = 0;
    while i<queue.len() {
        let pc = queue[i]+0;
        var handle = handles[i]+0;
        i += 1;
        if seen[pc]!=0 {
            if seen[pc]!=handle+1 { return false; }
            continue;
        }
        seen[pc] = handle+1;
        let block = body.blocks[pc];
        if block.kind==4 {
            if block.target.kind==2 || (block.target.kind==1 && (block.target.slot==handle ||
               (held.writable && touches(body,flow,pc,block.target,held)))) { return false; }
            queue.push(block.other);
            handles.push(handle);
        } else if block.kind==5 {
            var j: usize = 0;
            while j<block.ends.len() {
                let slot = block.ends[j];
                var root = Node.new(2,block.span);
                root.slot = slot;
                if slot==handle || ((body.locals[slot].flags & 3)==0 && touches(body,flow,pc,root,held)) { return false; }
                j += 1;
            }
        } else if block.kind==6 || block.kind==7 {
            let dest = block.target.slot;
            if dest==handle || touches(body,flow,pc,block.target,held) { return false; }
            if block.kind==7 {
                let single = block.args.len()==1 && block.args[0].slot==handle && block.target.children.len()==0;
                // Only bundled wait functions consume and drain all their task
                // arguments on every normal return. User wrappers have no such proof.
                if block.op==8 && block.slot<functions.len() && functions[block.slot].name.starts_with("$core_task_wait_") {
                    var i: usize = 0;
                    while i<block.args.len() && !(block.args[i].kind==1 && block.args[i].slot==handle) { i += 1; }
                    if i<block.args.len() { waited = true; continue; }
                }
                // Observation preserves both the handle and the linked loan.
                if single && block.op==5 && block.args[0].kind==2 && block.args[0].children.len()==0 &&
                   block.name.equals(String.new("task_ready")) {
                    queue.push(block.next);
                    handles.push(handle);
                    continue;
                }
                if single && block.op==5 && block.args[0].kind==1 &&
                   (block.name.equals(String.new("task_join")) || block.name.equals(String.new("task_cancel"))) {
                    waited = true;
                    continue;
                }
                if single && ((block.op==1 && block.args[0].kind==1) ||
                   (block.op==3 && block.args[0].kind==2 && block.args[0].children.len()==0)) {
                    if types.task_index(body.locals[dest].ty)>=types.tasks.len() { return false; }
                    handle = dest;
                } else if !independent(body,flow,pc,held,handle,sites,children) { return false; }
            }
        } else if block.kind!=3 { return false; }
        queue.push(block.next);
        handles.push(handle);
    }
    return waited;
}

// Compute every sibling's access set once, before exploring any interval.
pub fn violation(body: Builder, flow: Flow, graphs: Array<Builder>, types: Registry, functions: Array<Node>): usize {
    var sites: Array<usize> = [];
    var children: Array<Access> = [];
    var pc: usize = 0;
    while pc<body.blocks.len() {
        let block = body.blocks[pc];
        if block.kind==7 && block.op==19 {
            var j: usize = 0;
            while j<block.args.len() && block.args[j].kind!=2 { j += 1; }
            if j<block.args.len() {
                let child = graphs[block.slot];
                if flow.rows.len()!=body.blocks.len() || child.parameters.len()!=block.args.len() { return pc; }
                var held = Access.new(pc);
                while j<block.args.len() {
                    let arg = block.args[j];
                    let param = child.parameters[j];
                    j += 1;
                    if arg.kind!=2 { continue; }
                    if (child.locals[param].flags & 3)==2 { held.writable = true; }
                    let fields = task_fields(child,param);
                    let roots = flow.resolve(pc,arg);
                    if roots.places.len()==0 { return pc; }
                    var i: usize = 0;
                    while i<roots.places.len() {
                        if fields.len()==0 { held.paths.add(roots.places[i]); }
                        var k: usize = 0;
                        while k<fields.len() {
                            var projected = copy_place(roots.places[i]);
                            var step = Node.new(2,arg.span);
                            step.slot = fields[k];
                            projected.children.push(step);
                            held.paths.add(projected);
                            k += 1;
                        }
                        i += 1;
                    }
                }
                expand(flow,pc,held.paths);
                while sites.len()<body.blocks.len() { sites.push(0); }
                children.push(held);
                sites[pc] = children.len();
            }
        }
        pc += 1;
    }
    var i: usize = 0;
    while i<children.len() {
        if !verify(body,flow,children[i],sites,children,types,functions) { return children[i].site; }
        i += 1;
    }
    return body.blocks.len();
}
