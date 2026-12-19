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
    definitions: Array<usize>;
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

    fn access(self, body: Builder, types: crate.nominals.Registry, synchronous: bool, id: usize, place: Node,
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
                // Keep the original proof on its success path. A discharged conflict
                // cannot hide another loan at this same instruction.
                if synchronous && sequential(body,types,id,definition,self.flow.origins[loan],access,replacement) {
                    continue;
                }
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

    pub fn check(self, body: Builder, types: crate.nominals.Registry, synchronous: bool, function: usize, var evidence: crate.suspension.Evidence, var errors: Array<Diagnostic>) {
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
                    self.access(body,types,synchronous,i,block.args[0],exclusive,false,function,evidence,errors);
                    if op==13 { self.access(body,types,synchronous,i,block.args[1],false,false,function,evidence,errors); }
                }
                // A captured assignment target is reserved, not written,
                // until the right-hand side has finished evaluating.
                if op!=4 && op!=12 && op!=17 && op!=18 && !((op==8 || op==20) && (body.locals[block.target.slot].flags & 3)!=0) {
                    self.access(body,types,synchronous,i,block.target,true,true,function,evidence,errors);
                }
            }
            i += 1;
        }
    }
}

fn conflicts(body: Builder, synchronous: bool, summaries: Array<Fact>, writes: Array<Fact>, types: crate.nominals.Registry,
             items: Array<crate.modules.ModuleDecl>, function: usize, var evidence: crate.suspension.Evidence, var errors: Array<Diagnostic>) {
    let loans = Loans.new(body,summaries,writes,types,items);
    loans.check(body,types,synchronous,function,evidence,errors);
}

pub fn check(functions: Array<Node>, graphs: Array<Builder>, summaries: Array<Fact>, writes: Array<Fact>,
             types: crate.nominals.Registry,
             items: Array<crate.modules.ModuleDecl>, edges: crate.calls.Edges, var effects: Array<bool>, var evidence: crate.suspension.Evidence,
             var errors: Array<Diagnostic>) {
    crate.construction_state.validate(functions,graphs,summaries,writes,types,items,errors);
    if errors.len()!=0 { return; }
    var i: usize = 0;
    while i<graphs.len() {
        crate.structure.moves(graphs[i],types,items,errors);
        if errors.len()!=0 { return; }
        i += 1;
    }
    i = 0;
    while i<graphs.len() { conflicts(graphs[i],functions[i].flags==0,summaries,writes,types,items,i,evidence,errors); i += 1; }
    i = 0;
    while i<graphs.len() {
        let body = graphs[i];
        var missing: Array<Node> = [];
        crate.initialize.check(body,types,items,missing);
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
    let callers = edges.reverse();
    callers.propagate(effects);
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
    complete: bool;

    new(functions: Array<Node>, types: crate.nominals.Registry, items: Array<crate.modules.ModuleDecl>,
        first: crate.source.Span, remaining: usize, var errors: Array<Diagnostic>) {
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
        crate.ir_emit.emit(output,functions,self.graphs,self.summaries,self.writes,self.effects,self.evidence,types,items,symbols,sources);
    }

    pub fn accepted(self): bool {
        return self.complete && self.graphs.len()==self.effects.len() &&
            self.graphs.len()==self.summaries.len() && self.graphs.len()==self.writes.len();
    }
}

// A named whole-object binding holds identity between operations. It still
// keeps its owner alive. Arguments use separate, short-lived MIR borrows.
// Never release a reservation, a stored descriptor or an interior borrow.
fn sequential(body: Builder, types: crate.nominals.Registry, id: usize, definition: usize,
              origin: Origin, access: Origin, replacement: bool): bool {
    if definition>=body.blocks.len() || origin.places.len()!=1 || access.places.len()!=1 { return false; }
    let prior = body.blocks[definition];
    let owner = origin.places[0];
    let path = access.places[0];
    if prior.op!=4 || prior.target.children.len()!=0 || owner.children.len()!=0 ||
       owner.slot!=path.slot || contains(body.parameters,owner.slot) { return false; }
    let alias = prior.target.slot;
    let local = body.locals[alias];
    let root = body.locals[owner.slot];
    if local.name.len()==0 || local.name.at(0)==60 || (local.flags & 3)==0 ||
       (root.flags & 3)!=0 || !root.ty.equals(local.ty) { return false; }
    let key = types.find(root.ty);
    if key>=types.instances.len() || types.instances[key].ty.copyable { return false; }
    let current = body.blocks[id];
    if !replacement && current.op==4 {
        if path.children.len()!=0 { return false; }
        let name = body.locals[current.target.slot].name;
        if name.len()==0 || (name.at(0)==60 && !name.equals(String.new("<pattern view>")) &&
            !name.equals(String.new("<temporary>"))) { return false; }
    } else {
        // A scalar field update cannot invalidate the object or a subobject.
        // Replacement of the root, ownership moves and projected loans stay strict.
        if (replacement && current.op!=1 && current.op!=6) || (!replacement && current.op!=2) ||
           path.children.len()!=1 || path.children[0].kind!=2 { return false; }
        let index = path.children[0].slot;
        if index>=types.instances[key].fields.len() { return false; }
        let ty = types.instances[key].fields[index].name;
        if crate.hir.integer(ty)>=12 && !ty.equals(String.new("bool")) && !ty.equals(String.new("char")) &&
           !ty.equals(String.new("f32")) && !ty.equals(String.new("f64")) { return false; }
    }
    // Check the use shape too. A transformed MIR may pass a descriptor
    // directly to a call without creating the usual argument temporary.
    var i: usize = 0;
    while i<body.blocks.len() {
        let block = body.blocks[i];
        if block.kind==7 && (crate.flow.waits(block) || block.op==20) { return false; }
        if block.kind==7 && block.op!=2 && block.op!=4 && block.op!=12 {
            var j: usize = 0;
            while j<block.args.len() {
                if reads(block.args[j],alias) { return false; }
                j += 1;
            }
        }
        i += 1;
    }
    return true;
}
