// Provisional COLI diagnostics after result and storage feedback.
// A binding can survive its original holder via a stored descriptor.
use crate.provenance.{Flow,Origin,contains};
use core.string.String;
use crate.hir.Node;
use crate.loader.site;
use crate.flow.{Block,Builder};
use crate.returns.Fact;
use crate.diagnostic.{Diagnostic,DiagnosticNote};
use crate.initialize.overlaps;

fn reads(place: Node, local: usize): bool {
    if place.kind!=1 && place.kind!=2 { return false; }
    if place.slot==local { return true; }
    var i: usize = 0;
    while i<place.children.len() {
        if place.children[i].kind==4 && place.children[i].slot==local { return true; }
        i += 1;
    }
    return false;
}

fn push(var queue: Array<usize>, var seen: Array<bool>, next: usize) {
    if !seen[next] {
        seen[next] = true;
        queue.push(next);
    }
}

pub fn uses(block: Block, local: usize): bool {
    if (block.kind!=7 || block.target.children.len()!=0) && reads(block.target,local) { return true; }
    var i: usize = 0;
    while i<block.args.len() {
        if reads(block.args[i],local) { return true; }
        i += 1;
    }
    return false;
}

// A later use may read a child created by reborrowing the original slot.
// Check the incoming definition instead of comparing local names.
fn later(body: Builder, flow: Flow, start: usize, loan: usize): usize {
    var queue: Array<usize> = [];
    var seen: Array<bool> = [];
    while seen.len()<body.blocks.len() { seen.push(false); }
    seen[start] = true;
    push(queue,seen,body.blocks[start].next);
    if body.blocks[start].kind>=6 { push(queue,seen,body.blocks[start].other); }
    var i: usize = 0;
    while i<queue.len() {
        let id = queue[i];
        let block = body.blocks[id];
        i += 1;
        let row = flow.rows[id];
        var j: usize = 0;
        while j<row.loans.len() {
            let source = row.loans[j];
            if (source==loan || contains(flow.origins[source].parents,loan)) &&
               uses(block,row.paths[j].slot) { return id; }
            j += 1;
        }
        if block.kind>=3 { push(queue,seen,block.next); }
        if block.kind==4 || block.kind>=6 { push(queue,seen,block.other); }
    }
    return body.blocks.len();
}

// Canonicalize a frozen array index as a local plus a constant modulo
// 2^64. A missing base denotes a constant. Keep the two operands separate
// when a definition is ambiguous, cyclic or outside the analysis budget.
class Index {
    pub base: usize;
    pub offset: u128;
    pub remaining: usize;
    new(base: usize, offset: u128, remaining: usize) {
        self.base = base;
        self.offset = offset & 18446744073709551615;
        self.remaining = remaining;
    }
}

fn linear(body: Builder, definitions: Array<usize>, slot: usize, depth: usize, budget: usize): Index {
    let count = body.locals.len();
    let entry = definitions[slot];
    if depth==16 || budget==0 || entry==0 || entry>body.blocks.len() { return Index.new(slot,0,budget); }
    let block = body.blocks[entry-1];
    if block.op==1 || block.op==2 {
        let arg = block.args[0];
        if arg.kind==3 { return Index.new(count,arg.bits,budget-1); }
        if arg.children.len()==0 { return linear(body,definitions,arg.slot,depth+1,budget-1); }
    } else if block.op==6 && block.args[0].kind==1 && block.args[1].kind==1 &&
              (block.name.equals(String.new("+")) || block.name.equals(String.new("-"))) {
        let rhs = linear(body,definitions,block.args[1].slot,0,budget-1);
        if rhs.base==count {
            let lhs = linear(body,definitions,block.args[0].slot,depth+1,rhs.remaining);
            if block.name.equals(String.new("-")) {
                return Index.new(lhs.base,lhs.offset+18446744073709551616-rhs.offset,lhs.remaining);
            }
            return Index.new(lhs.base,lhs.offset+rhs.offset,lhs.remaining);
        }
        return Index.new(slot,0,rhs.remaining);
    }
    return Index.new(slot,0,budget-1);
}

fn index_source(body: Builder, definitions: Array<usize>, step: Node): Index {
    if step.kind==5 { return Index.new(body.locals.len(),step.slot as u128,64); }
    return linear(body,definitions,step.slot,0,64);
}

// A conditional acceptance belongs to one direct call. Retain the two
// index operands at that call for the subsequent lowering pass.
pub fn guarded(body: Builder, definitions: Array<usize>, loan: usize, access: usize, a: Node, b: Node, function: usize, var evidence: crate.suspension.Evidence): bool {
    var i: usize = 0;
    while i<a.children.len() && i<b.children.len() {
        let x = a.children[i];
        let y = b.children[i];
        if x.kind!=y.kind || x.slot!=y.slot {
            if x.kind<4 || y.kind<4 || (x.kind==5 && y.kind==5) { return false; }
            let left = index_source(body,definitions,x);
            let right = index_source(body,definitions,y);
            if left.base==right.base && left.offset==right.offset { return false; }
            let holder = body.blocks[loan].target.slot;
            var id = body.blocks[loan].next;
            var reached = false;
            var n: usize = 0;
            while n<256 {
                if id==access { reached = true; }
                let block = body.blocks[id];
                if block.kind==7 && block.op==8 {
                    if !reached { return false; }
                    var j: usize = 0;
                    while j<block.args.len() {
                        if block.args[j].kind==2 && block.args[j].slot==holder {
                            if left.base!=right.base {
                                evidence.guards.push(crate.suspension.Guard.new(function,id,loan,access,x,y));
                            }
                            return true;
                        }
                        j += 1;
                    }
                    return false;
                }
                if block.kind!=3 && block.kind!=6 && block.kind!=7 { return false; }
                if id!=access && block.kind==7 && x.kind==4 && block.target.slot==x.slot { return false; }
                id = block.next;
                n += 1;
            }
            return false;
        }
        i += 1;
    }
    return false;
}

fn report(body: Builder, flow: Flow, id: usize, loan: usize, text: str, var errors: Array<Diagnostic>) {
    var error = Diagnostic.new("E0381",String.new(text),site(body.blocks[id].span));
    let places = flow.origins[loan].places;
    var i: usize = 0;
    while i<places.len() {
        let local = body.locals[places[i].slot];
        var message = String.new("borrowed target '");
        message.append_string(local.name);
        message.append("' originates here");
        error.notes.push(DiagnosticNote.new(site(local.span),message));
        i += 1;
    }
    let definition = flow.defs[loan].site;
    if definition<body.blocks.len() {
        error.notes.push(DiagnosticNote.new(site(body.blocks[definition].span),String.new("the borrow is created here")));
    }
    let next = later(body,flow,id,loan);
    if next<body.blocks.len() {
        error.notes.push(DiagnosticNote.new(site(body.blocks[next].span),String.new("this later use keeps the borrow live")));
    }
    errors.push(error);
}

fn conflict(body: Builder, definitions: Array<usize>, definition: usize, id: usize,
            origin: Origin, access: Origin, replacement: bool, function: usize, var evidence: crate.suspension.Evidence): bool {
    var i: usize = 0;
    while i<access.places.len() {
        let path = access.places[i];
        var j: usize = 0;
        while j<origin.places.len() {
            let borrowed = origin.places[j];
            if overlaps(borrowed,path) && (replacement || definition>=body.blocks.len() || body.blocks[definition].op!=4 ||
                !guarded(body,definitions,definition,id,borrowed,path,function,evidence)) { return true; }
            j += 1;
        }
        i += 1;
    }
    return false;
}

class Loans {
    pub definitions: Array<usize>;
    flow: Flow;
    new(body: Builder, summaries: Array<Fact>, writes: Array<Fact>,
        types: crate.nominals.Registry, items: Array<crate.modules.ModuleDecl>) {
        var definitions: Array<usize> = [];
        while definitions.len()<body.locals.len() { definitions.push(0); }
        var i: usize = 0;
        while i<body.parameters.len() {
            definitions[body.parameters[i]] = body.blocks.len()+1;
            i += 1;
        }
        i = 0;
        while i<body.blocks.len() {
            let block = body.blocks[i];
            if block.kind==7 && block.target.children.len()==0 {
                let slot = block.target.slot;
                let old = definitions[slot];
                definitions[slot] = if old==0 {i+1} else {body.blocks.len()+1};
            }
            i += 1;
        }
        self.definitions = definitions;
        self.flow = Flow.new(body,summaries,writes,types,items);
    }

    fn access(self, body: Builder, id: usize, place: Node,
              exclusive: bool, replacement: bool, function: usize, var evidence: crate.suspension.Evidence, var errors: Array<Diagnostic>) {
        var i = self.flow.incoming.starts[id];
        let end = self.flow.incoming.starts[id+1];
        if i==end { return; }
        let access = self.flow.resolve(id,place);
        while i<end {
            let loan = self.flow.incoming.targets[i];
            let definition = self.flow.defs[loan].site;
            i += 1;
            if (definition<body.blocks.len() && body.blocks[definition].op==12) || contains(access.ancestors,loan) ||
               (!exclusive && !self.flow.defs[loan].exclusive) { continue; }
            if conflict(body,self.definitions,definition,id,self.flow.origins[loan],access,replacement,function,evidence) {
                let text = if replacement {"replacement conflicts with a borrow that is used later"}
                           else {"access conflicts with a borrow that is used later"};
                report(body,self.flow,id,loan,text,errors);
                break;
            }
        }
    }

    fn boundary(self, body: Builder, id: usize, var errors: Array<Diagnostic>) {
        let ends = body.blocks[id].ends;
        var i = self.flow.incoming.starts[id];
        while i<self.flow.incoming.starts[id+1] {
            let loan = self.flow.incoming.targets[i];
            let places = self.flow.origins[loan].places;
            var j: usize = 0;
            while j<places.len() {
                let root = places[j].slot;
                var external = (body.locals[root].flags & 3)!=0;
                var k: usize = 0;
                while k<places[j].children.len() {
                    if places[j].children[k].kind==1 { external = true; }
                    k += 1;
                }
                if contains(ends,root) && !(external && contains(body.parameters,root)) &&
                   !crate.cleanup_loans.safe(body,self.flow,id,loan,root) {
                    report(body,self.flow,id,loan,"borrow outlives its local target",errors);
                    break;
                }
                j += 1;
            }
            i += 1;
        }
    }

    pub fn check(self, body: Builder, function: usize, var evidence: crate.suspension.Evidence, var errors: Array<Diagnostic>) {
        if self.flow.defs.len()==0 { return; }
        var i: usize = 0;
        while i<body.blocks.len() {
            let block = body.blocks[i];
            if self.flow.cyclic[i] {
                errors.push(Diagnostic.new("E0381",String.new("cyclic reborrowing across loop iterations is not yet supported"),site(block.span)));
            }
            if block.kind==5 { self.boundary(body,i,errors); }
            if block.kind==7 {
                let op = block.op;
                if op==2 || op==3 || op==4 || op==11 || op==13 || op==17 || op==18 ||
                   (op==5 && (block.name.equals(String.new("raw_addr")) || block.name.equals(String.new("raw_addr_mut")))) {
                    let exclusive = op==3 || (op==4 && (body.locals[block.target.slot].flags & 3)==2) ||
                                    (op==5 && block.name.equals(String.new("raw_addr_mut")));
                    self.access(body,i,block.args[0],exclusive,false,function,evidence,errors);
                    if op==13 { self.access(body,i,block.args[1],false,false,function,evidence,errors); }
                }
                // A captured assignment target is reserved, not written,
                // until the right-hand side has finished evaluating.
                if op!=4 && op!=12 && op!=17 && op!=18 && !((op==8 || op==20) && (body.locals[block.target.slot].flags & 3)!=0) {
                    self.access(body,i,block.target,true,true,function,evidence,errors);
                }
            }
            i += 1;
        }
    }
}

fn conflicts(functions: Array<Node>, body: Builder, summaries: Array<Fact>, writes: Array<Fact>, types: crate.nominals.Registry,
             items: Array<crate.modules.ModuleDecl>, function: usize, effects: Array<bool>, exposes: Array<bool>, var evidence: crate.suspension.Evidence, var errors: Array<Diagnostic>) {
    let loans = Loans.new(body,summaries,writes,types,items);
    loans.check(body,function,evidence,errors);
    if errors.len()==0 { local_addresses(functions,body,loans.definitions,effects,exposes,types,items,errors); }
}

// Follow aliases from one address definition along normal and cleanup edges.
// The low bits are 0 while live, 1 after storage end and 2 after suspension.
// Bit 2 preserves integer encodings through calls and aggregate projections.
// Each block has a sparse list of incoming (alias, lifetime state) pairs. A complete
// overwrite kills the old value on the success edge only.
[Copy] struct AddressPath {
    pub block: usize
    pub alias: usize
    pub expired: u8
    pub previous: usize
    new(block: usize, alias: usize, expired: u8, previous: usize) {
        self.block = block;
        self.alias = alias;
        self.expired = expired;
        self.previous = previous;
    }
}

class AddressPaths {
    pub work: Array<AddressPath>
    heads: Array<usize>
    new(count: usize) {
        let work: Array<AddressPath> = [];
        var heads: Array<usize> = [];
        while heads.len()<count { heads.push(0); }
        self.work = work;
        self.heads = heads;
    }
    pub fn add(var self, block: usize, alias: usize, expired: u8) {
        var index = self.heads[block];
        while index!=0 {
            let path = self.work[index-1];
            if path.alias==alias && path.expired==expired { return; }
            index = path.previous;
        }
        self.work.push(AddressPath.new(block,alias,expired,self.heads[block]));
        self.heads[block] = self.work.len();
    }
}

fn raw_payload(key: String, types: crate.nominals.Registry, items: Array<crate.modules.ModuleDecl>): bool {
    var visited: Array<usize> = [];
    return crate.suspension.contains_raw(key,types,items,visited);
}

// A comparison or a scalar load ends the address dependency. An integer
// transformation (including masking and shifts) does not prove erasure.
fn carries_address(block: Block, body: Builder, encoded: bool, exposes: Array<bool>, types: crate.nominals.Registry, items: Array<crate.modules.ModuleDecl>): bool {
    let result = body.locals[block.target.slot].ty;
    // Reading the word does not return the address used to access it.
    if block.op==21 { return false; }
    if block.op==2 && !encoded && block.args[0].children.len()!=0 && crate.io_calls.scalar(result) {
        return false;
    }
    if block.op==5 {
        if block.name.equals(String.new("raw_read")) || block.name.equals(String.new("raw_addr")) ||
           block.name.equals(String.new("raw_addr_mut")) { return false; }
        return crate.hir.integer(result)<12 || raw_payload(result,types,items);
    }
    if block.op==6 {
        return !block.name.equals(String.new("raw_write")) &&
               (crate.hir.integer(result)<12 || raw_payload(result,types,items));
    }
    if block.op==8 || block.op==20 {
        if result.equals(String.new("()")) || result.equals(String.new("bool")) { return false; }
        return raw_payload(result,types,items) || encoded || crate.suspension.suspends(block,exposes);
    }
    return true;
}

// Reborrows and saved assignment targets introduce temporary descriptors.
// Resolve these before deciding whether a write reaches caller storage.
fn place_root(body: Builder, definitions: Array<usize>, slot: usize): usize {
    var root = slot;
    var steps: usize = 0;
    while steps<body.locals.len() && (body.locals[root].flags & 3)!=0 {
        let id = definitions[root];
        if id==0 || id>body.blocks.len() { break; }
        let b = body.blocks[id-1];
        if b.op!=4 && b.op!=12 && b.op!=17 && b.op!=18 { break; }
        root = b.args[0].slot;
        steps += 1;
    }
    return root;
}

// Recover the local storage behind an indirect access when its address
// has one reaching definition per step. Stop at calls and ambiguous joins.
fn storage_root(body: Builder, definitions: Array<usize>, operand: Node): usize {
    var slot = operand.slot;
    var steps: usize = 0;
    while steps<body.locals.len() {
        let id = definitions[slot];
        if id==0 || id>body.blocks.len() { break; }
        let b = body.blocks[id-1];
        if b.op==5 && (b.name.equals(String.new("raw_addr")) || b.name.equals(String.new("raw_addr_mut"))) {
            return place_root(body,definitions,b.args[0].slot);
        }
        if b.op!=1 && b.op!=2 && b.op!=7 && !(b.op==5 && b.name.equals(String.new("raw_field"))) &&
           !(b.op==6 && (b.name.equals(String.new("raw_add")) || b.name.equals(String.new("raw_sub")))) { break; }
        if b.args[0].kind==3 || b.args[0].children.len()!=0 { break; }
        slot = b.args[0].slot;
        steps += 1;
    }
    return body.locals.len();
}

// A successful store through an exact, unprojected address replaces the
// whole slot. A cast, offset, reborrow or ambiguous definition is not proof
// of a complete write, even when the element types happen to match.
fn replaces_slot(body: Builder, definitions: Array<usize>, operand: Node, slot: usize): bool {
    var pointer = operand.slot;
    var steps: usize = 0;
    while steps<body.locals.len() {
        let id = definitions[pointer];
        if id==0 || id>body.blocks.len() { return false; }
        let b = body.blocks[id-1];
        if b.op==5 && b.name.equals(String.new("raw_addr_mut")) {
            return b.args[0].slot==slot && b.args[0].children.len()==0;
        }
        if (b.op!=1 && b.op!=2) || b.args[0].kind==3 || b.args[0].children.len()!=0 { return false; }
        pointer = b.args[0].slot;
        steps += 1;
    }
    return false;
}

fn escape(start: Block, block: Block, var errors: Array<Diagnostic>) {
    var d = Diagnostic.new("E0506",String.new("raw address may outlive its local storage"),site(block.span));
    d.notes.push(DiagnosticNote.new(site(start.span),String.new("address of local storage taken here")));
    errors.push(d);
}

fn store_path(body: Builder, start: Block, block: Block, root: usize, local: bool, state: u8, var paths: AddressPaths,
              var errors: Array<Diagnostic>) {
    if root==body.locals.len() || (body.locals[root].flags & 3)!=0 {
        if local { escape(start,block,errors); }
        return;
    }
    paths.add(block.next,root,state);
}

// A call may place any input in a mutable receiver, output argument or
// writable pointer slot. Preserve such dependencies along unwind edges too.
fn call_writes(body: Builder, definitions: Array<usize>, block: Block, start: Block, slot: usize, local: bool, state: u8,
               types: crate.nominals.Registry, items: Array<crate.modules.ModuleDecl>, var paths: AddressPaths,
               var errors: Array<Diagnostic>) {
    var i: usize = 0;
    while i<block.args.len() {
        let arg = block.args[i];
        i += 1;
        if arg.kind==3 || arg.slot==slot { continue; }
        let key = body.locals[arg.slot].ty;
        var root = body.locals.len();
        if arg.kind==2 && (body.locals[arg.slot].flags & 3)!=1 &&
           (raw_payload(key,types,items) || (state & 4)!=0) {
            root = place_root(body,definitions,arg.slot);
        } else if crate.io_calls.writable(key) && (raw_payload(crate.io_calls.element(key),types,items) ||
                  (state & 4)!=0) {
            root = storage_root(body,definitions,arg);
        } else { continue; }
        store_path(body,start,block,root,local,state,paths,errors);
        if errors.len()!=0 { return; }
        if root<body.locals.len() { paths.add(block.other,root,state); }
    }
}

fn consumed(body: Builder, block: Block, slot: usize, success: bool, types: crate.nominals.Registry,
            items: Array<crate.modules.ModuleDecl>): bool {
    if block.kind!=7 || slot>=body.locals.len() || (body.locals[slot].flags & 3)!=0 { return false; }
    if block.op==3 && success && block.args[0].slot==slot && block.args[0].children.len()==0 { return true; }
    if !crate.exits.consumes(block,success) { return false; }
    var i: usize = if block.op==20 {1} else {0};
    while i<block.args.len() {
        let v = block.args[i];
        if v.kind==1 && v.slot==slot { return (crate.reachability.properties(body.locals[slot].ty,types,items) & 4)!=0; }
        i += 1;
    }
    return false;
}

fn address_paths(functions: Array<Node>, body: Builder, start: Block, definitions: Array<usize>, effects: Array<bool>, exposes: Array<bool>,
                 drops: Array<usize>, addressed: Array<usize>, types: crate.nominals.Registry,
                 items: Array<crate.modules.ModuleDecl>, var errors: Array<Diagnostic>) {
    let local = start.name.equals(String.new("raw_addr")) || start.name.equals(String.new("raw_addr_mut"));
    let owner = if local {place_root(body,definitions,start.args[0].slot)} else {body.locals.len()};
    let movable = local && (crate.reachability.properties(body.locals[owner].ty,types,items) & 4)!=0;
    var paths = AddressPaths.new(body.blocks.len());
    paths.add(start.next,start.target.slot,if local {0} else {4});
    var cursor: usize = 0;
    while cursor<paths.work.len() {
        let slot = paths.work[cursor].alias+0;
        let incoming = paths.work[cursor].expired;
        let ended = incoming & 3;
        let encoding = incoming & 4;
        let index = paths.work[cursor].block+0;
        cursor += 1;
        let block = body.blocks[index];
        var load = false;
        if block.kind==7 && ((block.op==5 && block.name.equals(String.new("raw_read"))) ||
           (block.op==21 && block.args.len()!=0 && !block.name.equals(String.new("atomic_store")))) {
            let root = storage_root(body,definitions,block.args[0]);
            let ty = body.locals[block.target.slot].ty;
            // At a join, any address-taken slot with an address payload may alias.
            load = root==slot || (root==body.locals.len() && contains(addressed,slot) &&
                   (raw_payload(ty,types,items) || (encoding!=0 && crate.hir.integer(ty)<12)));
        }
        // Reserving an entire destination for replacement reads no old bits.
        let replacement = block.kind==6 && block.target.children.len()==0;
        let cleanup = (block.kind==5 && contains(block.ends,slot)) ||
                      (block.kind==7 && block.target.slot==slot && block.target.children.len()==0);
        if ended!=0 && cleanup && (contains(drops,slot) || (encoding!=0 &&
           (body.locals[slot].flags & 3)==0 && (crate.reachability.properties(body.locals[slot].ty,types,items) & 4)!=0)) {
            if ended==2 {
                errors.push(Diagnostic.new("E0950",String.new("cleanup can observe an address after suspension"),site(block.span)));
            } else { escape(start,block,errors); }
            return;
        }
        if load || (!replacement && uses(block,slot)) {
            if ended==2 || (block.kind==7 && crate.suspension.suspends(block,effects)) {
                errors.push(Diagnostic.new("E0950",String.new("a raw address cannot survive suspension through an integer or alias"),site(block.span)));
                return;
            }
            if local && (block.kind==2 || ended==1) {
                escape(start,block,errors);
                return;
            }
            var output = encoding;
            if block.kind==7 && ((block.op==5 && (block.name.equals(String.new("raw_expose")) ||
               block.name.equals(String.new("raw_expose_mut")))) ||
               ((block.op==8 || block.op==20) && crate.suspension.suspends(block,exposes))) { output = 4; }
            // The embedded fopen reads the path and mode synchronously and
            // returns an independent stream. Other imports may return aliases.
            let fresh = block.kind==7 && block.op==8 && functions[block.slot].name.equals(String.new("$core_fs::fopen"));
            if load || (block.kind==7 && !fresh && carries_address(block,body,encoding!=0,exposes,types,items)) {
                let target = block.target;
                if target.children.len()!=0 && target.children[0].kind==1 {
                    store_path(body,start,block,place_root(body,definitions,target.slot),local,output,paths,errors);
                } else { paths.add(block.next,target.slot,output); }
            }
            // Compare-exchange may fail. Track a possible write of the desired
            // value, while keeping the previous dependency alive at the join.
            if block.kind==7 && block.op==21 && block.args.len()>1 && reads(block.args[block.args.len()-1],slot) {
                store_path(body,start,block,storage_root(body,definitions,block.args[0]),local,output,paths,errors);
            }
            if block.kind==7 && block.op==6 && block.name.equals(String.new("raw_write")) && reads(block.args[1],slot) {
                store_path(body,start,block,storage_root(body,definitions,block.args[0]),local,output,paths,errors);
            }
            if block.kind==7 && (block.op==8 || block.op==20) {
                call_writes(body,definitions,block,start,slot,local,output,types,items,paths,errors);
            }
            if errors.len()!=0 { return; }
        }
        if block.kind<3 { continue; }
        var state = ended;
        if block.kind==7 && crate.suspension.suspends(block,effects) { state = 2; }
        if (block.kind==4 || block.kind>=6) && !consumed(body,block,slot,false,types,items) {
            let moved = movable && consumed(body,block,owner,false,types,items);
            paths.add(block.other,slot,encoding | (if moved {1} else {state}));
        }
        if block.kind==7 && block.target.slot==slot && block.target.children.len()==0 { continue; }
        if block.kind==7 && block.op==6 && block.name.equals(String.new("raw_write")) &&
           replaces_slot(body,definitions,block.args[0],slot) { continue; }
        if (block.kind==5 && contains(block.ends,slot)) || consumed(body,block,slot,true,types,items) { continue; }
        if (block.kind==5 && contains(block.ends,owner)) ||
           (movable && block.kind==7 && (consumed(body,block,owner,true,types,items) ||
           (block.target.slot==owner && block.target.children.len()==0))) { state = 1; }
        paths.add(block.next,slot,state | encoding);
    }
}

fn local_addresses(functions: Array<Node>, body: Builder, definitions: Array<usize>, effects: Array<bool>, exposes: Array<bool>, types: crate.nominals.Registry, items: Array<crate.modules.ModuleDecl>,
                   var errors: Array<Diagnostic>) {
    var starts: Array<usize> = [];
    var addressed: Array<usize> = [];
    var i: usize = 0;
    while i<body.blocks.len() {
        let block = body.blocks[i];
        if block.kind==7 && block.op==5 {
            if block.name.equals(String.new("raw_addr")) || block.name.equals(String.new("raw_addr_mut")) {
                addressed.push(place_root(body,definitions,block.args[0].slot));
                starts.push(i);
            } else if block.name.equals(String.new("raw_expose")) || block.name.equals(String.new("raw_expose_mut")) {
                starts.push(i);
            }
        }
        i += 1;
    }
    if starts.len()==0 { return; }
    // A single syntactic definition is insufficient if an address or a
    // mutable loan can rebind the pointer. Retain its old dependencies,
    // but do not use that definition to prove a load or a full overwrite.
    var stable = definitions.copy();
    i = 0;
    while i<body.blocks.len() {
        let block = body.blocks[i];
        if block.kind==7 && ((block.op==5 && block.name.equals(String.new("raw_addr_mut"))) ||
           ((block.op==4 || block.op==17 || block.op==18) && (body.locals[block.target.slot].flags & 3)==2)) {
            let root = place_root(body,definitions,block.args[0].slot);
            if crate.io_calls.pointer(body.locals[root].ty) { stable[root] = body.blocks.len()+1; }
        }
        i += 1;
    }
    let drops = crate.suspension.drop_slots(body,types,items);
    i = 0;
    while i<starts.len() && errors.len()==0 {
        address_paths(functions,body,body.blocks[starts[i]],stable,effects,exposes,drops,addressed,types,items,errors);
        i += 1;
    }
}

pub fn check(functions: Array<Node>, graphs: Array<Builder>, summaries: Array<Fact>, writes: Array<Fact>,
             types: crate.nominals.Registry,
             items: Array<crate.modules.ModuleDecl>, edges: crate.calls.Edges, var effects: Array<bool>, var evidence: crate.suspension.Evidence,
             var errors: Array<Diagnostic>) {
    crate.construction_state.validate(functions,graphs,summaries,writes,types,items,errors);
    if errors.len()!=0 { return; }
    var i: usize = 0;
    var exposes: Array<bool> = [];
    while i<graphs.len() {
        var j: usize = 0;
        while j<graphs[i].blocks.len() {
            let b = graphs[i].blocks[j];
            if b.op==5 && (b.name.equals(String.new("raw_expose")) || b.name.equals(String.new("raw_expose_mut"))) { break; }
            j += 1;
        }
        exposes.push(j<graphs[i].blocks.len());
        crate.structure.moves(graphs[i],types,items,errors);
        if errors.len()!=0 { return; }
        i += 1;
    }
    i = 0;
    let callers = edges.reverse();
    callers.propagate(effects);
    callers.propagate(exposes);
    while i<graphs.len() { conflicts(functions,graphs[i],summaries,writes,types,items,i,effects,exposes,evidence,errors); i += 1; }
    i = 0;
    while i<graphs.len() {
        let body = graphs[i];
        var missing: Array<Node> = [];
        if effects[i] {
            let watched = crate.suspension.drop_slots(body,types,items);
            var waits: Array<bool> = [];
            var b: usize = 0;
            while watched.len()!=0 && b<body.blocks.len() {
                let block = body.blocks[b];
                waits.push(block.kind==7 && crate.suspension.suspends(block,effects));
                b += 1;
            }
            let at = crate.initialize.check_cleanup(body,types,items,watched,waits,missing);
            if at<body.blocks.len() {
                errors.push(Diagnostic.new("E0950",String.new("a pending destructor may read a raw pointer after suspension"),site(body.blocks[at].span)));
                return;
            }
        } else { crate.initialize.check(body,types,items,missing); }
        var j: usize = 0;
        while j<missing.len() {
            let path = missing[j];
            var message = String.new("use of moved or uninitialized place '");
            message.append_string(body.locals[path.slot].name);
            message.append("'");
            errors.push(Diagnostic.new("E0384",message,site(body.blocks[path.parameter].span)));
            j += 1;
        }
        i += 1;
    }
    if errors.len()!=0 { return; }
    crate.suspension.check(functions,graphs,summaries,effects,types,items,evidence,errors);
    if errors.len()!=0 { return; }
    i = 0;
    while i<graphs.len() {
        let message = crate.structure.calls(graphs[i],graphs,types,items);
        if message!="" {
            errors.push(Diagnostic.new("E0401",String.new(message),site(functions[i].span)));
            return;
        }
        let failed = crate.exits.leaked(graphs[i],types,items);
        if failed<graphs[i].blocks.len() {
            errors.push(Diagnostic.new("E0401",String.new("MIR exit leaks an ownership token without cleanup"),site(graphs[i].blocks[failed].span)));
            return;
        }
        i += 1;
    }
    i = 0;
    while i<graphs.len() {
        if crate.construction_state.method(functions[i].name,String.new("$drop")) && graphs[i].parameters.len()!=0 &&
           crate.construction_state.replaces(i,graphs,summaries,writes,types,items) {
            errors.push(Diagnostic.new("E0391",String.new("destructor cannot replace its finalizing target, including through aliases or calls"),site(functions[i].span)));
            return;
        }
        i += 1;
    }
}

// Compare proposed metadata against facts derived from the exact graph.
// The order is the physical function order, including specializations.
pub fn contracts(actual: Array<Fact>, writes: Array<Fact>, effects: Array<bool>, expected: Array<Fact>,
                 published: Array<Fact>, suspension: Array<bool>): bool {
    if actual.len()!=expected.len() || actual.len()!=published.len() || actual.len()!=suspension.len() ||
       actual.len()!=writes.len() || actual.len()!=effects.len() { return false; }
    var i: usize = 0;
    while i<actual.len() {
        if effects[i]!=suspension[i] || !actual[i].same(expected[i]) || !writes[i].same(published[i]) { return false; }
        i += 1;
    }
    return true;
}

// The public check boundary owns the graphs it verifies. No constructor
// accepts a stored success bit or a caller-supplied loan, write or effect
// table. Lower again from the converged bodies and retain evidence only
// with that immutable graph. A failed check exposes diagnostics alone.
pub class Checked {
    graphs: Array<Builder>;
    summaries: Array<Fact>;
    writes: Array<Fact>;
    effects: Array<bool>;
    evidence: crate.suspension.Evidence;
    model: crate.lira.Model;
    complete: bool;

    new(functions: Array<Node>, types: crate.nominals.Registry, items: Array<crate.modules.ModuleDecl>,
        first: crate.source.Span, remaining: usize, early: bool, var cache: crate.semantic_cache.Cache, var errors: Array<Diagnostic>) {
        var graphs: Array<Builder> = [];
        var summaries: Array<Fact> = [];
        var writes: Array<Fact> = [];
        var effects: Array<bool> = [];
        var evidence = crate.suspension.Evidence.new();
        var edges = crate.calls.Edges.new();
        var issues: Array<crate.returns.Failure> = [];
        var i: usize = 0;
        while i<functions.len() && errors.len()==0 {
            var graph = Builder.new();
            graph.lower(functions[i],types);
            if !crate.structure.validate(graph,i,functions,types,items,errors) { break; }
            crate.reachability.prune(graph,types,items);
            effects.push(crate.flow.dependencies(graph,functions[i].flags!=0,edges));
            graphs.push(graph);
            i += 1;
        }
        // The provisional pass has no access to any inferred contract.
        // Never publish its output or diagnostics for rejected input.
        self.model = crate.lira.Model.new(functions,graphs,edges,early && errors.len()==0,cache);
        if errors.len()==0 {
            crate.returns.infer(graphs,edges,types,summaries,issues);
            if issues.len()==0 { crate.returns.check_storage(graphs,summaries,issues); }
            if issues.len()==0 { crate.returns.infer_writes(graphs,types,summaries,writes,issues,true,remaining); }
            if issues.len()!=0 {
                errors.push(crate.returns.diagnostic(functions,graphs,issues[0],first));
            } else {
                check(functions,graphs,summaries,writes,types,items,edges,effects,evidence,errors);
            }
        }
        self.complete = errors.len()==0;
        self.graphs = graphs;
        self.summaries = summaries;
        self.writes = writes;
        self.effects = effects;
        self.evidence = evidence;
    }

    pub fn matches(self, expected: Array<Fact>, published: Array<Fact>, suspension: Array<bool>): bool {
        return self.accepted() && contracts(self.summaries,self.writes,self.effects,expected,published,suspension);
    }

    pub fn emit(self, var output: crate.ir_module.Module, functions: Array<Node>, var types: crate.nominals.Registry,
                items: Array<crate.modules.ModuleDecl>, symbols: Array<crate.adapters.Symbol>, sources: Array<crate.source.Source>) {
        if !self.accepted() { output.fail("cannot emit unverified MIR"); return; }
        if output.mode==2 && self.model.models.len()!=0 { output.storage.models = self.model.models.copy(); }
        if output.mode!=0 && self.model.logical.len()!=0 { output.logical = self.model.logical.copy(); }
        if output.mode!=0 && self.model.turns.len()!=0 { output.turns = self.model.turns.copy(); }
        if output.mode!=0 && self.model.bounds.len()!=0 { output.bounds = self.model.bounds.copy(); }
        crate.ir_emit.emit(output,functions,self.graphs,self.summaries,self.writes,self.effects,self.evidence,types,items,symbols,sources);
    }

    pub fn accepted(self): bool {
        return self.complete && self.graphs.len()==self.effects.len() &&
            self.graphs.len()==self.summaries.len() && self.graphs.len()==self.writes.len();
    }
}
