// Physical lowering operates on fresh graphs. The original verified graphs
// remain the authority for argument modes, guard sites and effect summaries.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.hir.{Node,copy_place};
use crate.source.Span;
use crate.loader.site;
use crate.diagnostic.Diagnostic;
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.value_types.ValueType;
use crate.expressions.copy_name;
use crate.suspension.Evidence;
use crate.ir_module.Module;

fn bytes(key: String, types: Registry): usize {
    let product = types.shape(key);
    if product>=types.products.len() {
        let n = crate.ir_types.plain(key,types);
        return if n==0 {17} else {n};
    }
    let shape = types.products[product];
    if shape.array {
        let n = bytes(shape.fields[0].name,types);
        if n>16 || (n!=0 && shape.length>16/n) { return 17; }
        return n*shape.length;
    }
    var i: usize = 0;
    var n: usize = 0;
    while i<shape.fields.len() && n<=16 {
        n += bytes(shape.fields[i].name,types);
        i += 1;
    }
    return n;
}

class Contract {
    pub positions: Array<usize>;
    pub tuple: String;
    new() {
        let positions: Array<usize> = [];
        self.positions = positions;
        self.tuple = String.new("");
    }
}

fn plan(f: Builder, span: Span, fixed: bool, var types: Registry, items: Array<ModuleDecl>,
        var errors: Array<Diagnostic>): Contract {
    var c = Contract.new();
    var i: usize = 0;
    while i<f.parameters.len() {
        let p = f.locals[f.parameters[i]];
        if (p.flags & 3)==2 && bytes(p.ty,types)<=16 { c.positions.push(i+0); }
        i += 1;
    }
    if fixed || c.positions.len()==0 || (crate.reachability.properties(f.result,types,items) & 4)!=0 { return c; }
    var fields: Array<ValueType> = [];
    fields.push(types.canonical(f.result,span,errors));
    i = 0;
    while i<c.positions.len() {
        let p = f.locals[f.parameters[c.positions[i]]];
        fields.push(types.canonical(p.ty,span,errors));
        i += 1;
    }
    let result = types.tuple(fields,span,errors);
    c.tuple = copy_name(result.name);
    return c;
}

fn operand(kind: u8, slot: usize, span: Span): Node {
    var n = Node.new(kind,span);
    n.slot = slot;
    return n;
}

fn field(local: usize, index: usize, span: Span): Node {
    var n = operand(2,local,span);
    n.children.push(operand(2,index,span));
    return n;
}

fn local(var f: Builder, ty: String, name: str, span: Span): usize {
    let index = f.locals.len();
    var n = Node.new(2,span);
    n.flags = 4;
    n.ty = copy_name(ty);
    n.name = String.new(name);
    f.locals.push(n);
    f.owners.push(0);
    f.fields.push(0);
    return index;
}

fn evaluate(op: u8, dest: Node, next: usize, unwind: usize, span: Span): Block {
    var block = Block.new(span);
    block.kind = 7;
    block.op = op;
    block.target = dest;
    block.next = next;
    block.other = unwind;
    return block;
}

fn append(var f: Builder, block: Block): usize {
    let id = f.blocks.len();
    f.blocks.push(block);
    return id;
}

fn clone_eval(old: Block): Block {
    var b = evaluate(old.op,copy_place(old.target),old.next,old.other,old.span);
    b.slot = old.slot;
    b.name = copy_name(old.name);
    var i: usize = 0;
    while i<old.args.len() { b.args.push(copy_place(old.args[i])); i += 1; }
    return b;
}

fn index_arg(step: Node, span: Span): Node {
    if step.kind==4 { return operand(1,step.slot,span); }
    var n = Node.new(3,span);
    n.ty = String.new("usize");
    n.bits = step.slot as u128;
    return n;
}

fn guards(var f: Builder, id: usize, evidence: Evidence) {
    var i: usize = 0;
    while i<evidence.guards.len() {
        let guard = evidence.guards[i];
        i += 1;
        if guard.function!=id { continue; }
        let pc = guard.second;
        let first = site(f.blocks[guard.first].span);
        let last = site(f.blocks[pc].span);
        let span = if first.source==last.source {first.join(last)} else {site(last)};
        let moved = clone_eval(f.blocks[pc]);
        let unwind = moved.other+0;
        let access = append(f,moved);
        let flag = local(f,String.new("()"),"<disjoint>",span);
        var check = evaluate(6,operand(2,flag,span),access,unwind,span);
        check.name = String.new("assert_disjoint");
        check.args.push(index_arg(guard.left,span));
        check.args.push(index_arg(guard.right,span));
        f.blocks.set(pc,check);
    }
}

fn definition(f: Builder, arg: Node): usize {
    let n = f.blocks.len();
    if arg.children.len()==0 || arg.children[0].kind!=1 || (f.locals[arg.slot].flags & 3)==0 ||
       !f.locals[arg.slot].name.equals(String.new("<temporary>")) { return n; }
    var found = n;
    var i: usize = 0;
    while i<n {
        let block = f.blocks[i];
        if block.kind==7 && block.target.slot==arg.slot {
            if found!=n || block.op!=4 || block.target.children.len()!=0 { return n; }
            found = i;
        }
        i += 1;
    }
    return found;
}

fn copy_step(to: Node, origin: Node, next: usize, unwind: usize, span: Span): Block {
    var block = evaluate(2,to,next,unwind,span);
    block.args.push(origin);
    return block;
}

fn caller(var f: Builder, pc: usize, target: Builder, c: Contract, var retired: Array<usize>) {
    var call = clone_eval(f.blocks[pc]);
    let span = site(call.span);
    let unwind = call.other+0;
    let packed = c.tuple.len()!=0;
    var places: Array<Node> = [];
    var temps: Array<usize> = [];
    var i: usize = 0;
    while i<c.positions.len() {
        let pos = c.positions[i];
        let arg = copy_place(call.args[pos]);
        let def = definition(f,arg);
        var path = copy_place(arg);
        if def<f.blocks.len() {
            path = copy_place(f.blocks[def].args[0]);
            var j: usize = 1;
            while j<arg.children.len() { path.children.push(copy_place(arg.children[j])); j += 1; }
            retired.push(def);
        }
        let temp = local(f,target.locals[target.parameters[pos]].ty,"<copy-in>",span);
        call.args.set(pos,operand(if packed {1} else {2},temp,span));
        temps.push(temp);
        places.push(path);
        i += 1;
    }
    var after = call.next+0;
    var result = f.locals.len();
    if packed {
        result = local(f,c.tuple,"<copy-out>",span);
        after = append(f,copy_step(copy_place(call.target),field(result,0,span),after,unwind,span));
        call.target = operand(2,result,span);
    }
    i = places.len();
    while i>0 {
        i -= 1;
        let origin = if packed {field(result,i+1,span)} else {operand(2,temps[i],span)};
        after = append(f,copy_step(copy_place(places[i]),origin,after,unwind,span));
    }
    call.next = after;
    var start = append(f,call);
    i = temps.len();
    while i>0 {
        i -= 1;
        let block = copy_step(operand(2,temps[i],span),copy_place(places[i]),start,unwind,span);
        if i==0 { f.blocks.set(pc,block); }
        else { start = append(f,block); }
    }
}

fn callee(var f: Builder, c: Contract, span: Span) {
    let unreachable = append(f,Block.new(span));
    var i = c.positions.len();
    while i>0 {
        i -= 1;
        let pos = c.positions[i];
        let old = f.parameters[pos]+0;
        let ty = copy_name(f.locals[old].ty);
        let value = local(f,ty,"<copy-in>",span);
        f.parameters[pos] = value;
        var loan = evaluate(4,operand(2,old,span),f.entry,unreachable,span);
        loan.args.push(operand(2,value,span));
        let entry = append(f,loan);
        f.entry = entry;
    }
    f.result = copy_name(c.tuple);
    f.layout = 0;
    let count = f.blocks.len();
    i = 0;
    while i<count {
        if f.blocks[i].kind==2 {
            let at = site(f.blocks[i].span);
            let result = local(f,c.tuple,"<copy-out>",at);
            var done = Block.new(at);
            done.kind = 2;
            done.target = operand(1,result,at);
            let exit = append(f,done);
            var pack = evaluate(9,operand(2,result,at),exit,unreachable,at);
            pack.args.push(copy_place(f.blocks[i].target));
            var j: usize = 0;
            while j<c.positions.len() {
                pack.args.push(operand(1,f.parameters[c.positions[j]],at));
                j += 1;
            }
            f.blocks.set(i,pack);
        }
        i += 1;
    }
}

fn rewrite(var f: Builder, id: usize, functions: Array<Node>, graphs: Array<Builder>, contracts: Array<Contract>, evidence: Evidence) {
    let old = f.locals.len();
    guards(f,id,evidence);
    let count = f.blocks.len();
    var retired: Array<usize> = [];
    var i: usize = 0;
    while i<count {
        if f.blocks[i].kind==7 && f.blocks[i].op==8 && (f.locals[f.blocks[i].target.slot].flags & 3)==0 {
            let target = f.blocks[i].slot+0;
            if contracts[target].positions.len()!=0 { caller(f,i,graphs[target],contracts[target],retired); }
        }
        i += 1;
    }
    i = 0;
    while i<retired.len() {
        let pc = retired[i];
        let slot = f.blocks[pc].target.slot;
        let flags = f.locals[slot].flags & 252;
        f.locals[slot].flags = flags;
        let at = site(f.blocks[pc].span); var jump = Block.new(at);
        jump.kind = 3;
        jump.next = f.blocks[pc].next;
        f.blocks.set(pc,jump);
        i += 1;
    }
    if contracts[id].tuple.len()!=0 { callee(f,contracts[id],functions[id].span); }
    if old==f.locals.len() { return; }
    i = 0;
    while i<f.blocks.len() {
        if f.blocks[i].kind==5 && f.blocks[i].ends.len()==old {
            var ends: Array<usize> = [];
            var j: usize = 0;
            while j<old { ends.push(f.blocks[i].ends[j]+0); j += 1; }
            while j<f.locals.len() { ends.push(j+0); j += 1; }
            f.blocks[i].ends = ends;
        }
        i += 1;
    }
}

fn candidate(var m: Module, functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>, foreign: Array<bool>,
             views: Array<bool>, facts: Array<crate.returns.Fact>, evidence: Evidence, var types: Registry, items: Array<ModuleDecl>): Array<Builder> {
    let blocked = crate.ir_aliases.indirect(graphs);
    var contracts: Array<Contract> = [];
    var errors: Array<Diagnostic> = [];
    var changed = evidence.guards.len()!=0 || m.tuples.active || m.reductions.len()!=0 || m.loops.len()!=0 || m.regions.len()!=0;
    var physical: Array<Builder> = [];
    var i: usize = 0;
    while i<graphs.len() {
        let fixed = blocked[i] || effects[i] || foreign[i] || views[i] || functions[i].name.equals(String.new("main"));
        let c = plan(graphs[i],functions[i].span,fixed,types,items,errors);
        if errors.len()!=0 { m.fail("invalid physical result tuple"); return physical; }
        if views[i] || c.positions.len()!=0 { changed = true; }
        contracts.push(c);
        i += 1;
    }
    if !changed { return physical; }
    var edges = crate.calls.Edges.new();
    var suspension: Array<bool> = [];
    i = 0;
    while i<graphs.len() {
        var f = Builder.new();
        if views[i] { f.result_access = if facts[i].readonly {1} else {2}; }
        f.lower(functions[i],types);
        crate.reachability.prune(f,types,items);
        if !m.tuples.apply(f,i,functions[i].span,types) { m.fail("invalid compact tuple"); return physical; }
        if crate.provenance.contains(m.reductions,i) {
            let problem = crate.puro_reduce.apply(f,functions[i].span,types);
            if problem!="" || !crate.puro_proof.equivalent(graphs[i],f,8192) {
                m.fail("invalid wrapping sum");
                return physical;
            }
        }
        crate.puro_regions.rewrite(m,i,f);
        var j: usize = 0;
        while j<m.loops.len() {
            if m.loops[j].id==i && m.loops[j].peel { m.loops[j].cycle.peel(f); }
            j += 1;
        }
        rewrite(f,i,functions,graphs,contracts,evidence);
        let shape = crate.structure.problem(f,functions,types,items);
        if shape!="" { m.fail(shape); return physical; }
        suspension.push(crate.flow.dependencies(f,functions[i].flags!=0,edges));
        physical.push(f);
        i += 1;
    }
    let callers = edges.reverse();
    callers.propagate(suspension);
    i = 0;
    while i<physical.len() {
        let f = physical[i];
        if suspension[i]!=effects[i] { m.fail("physical lowering changed suspension"); return physical; }
        let signature = crate.structure.calls(f,physical,types,items);
        if signature!="" { m.fail(signature); return physical; }
        crate.structure.moves(f,types,items,errors);
        if errors.len()!=0 { m.fail("physical lowering moved a protected field"); return physical; }
        var missing: Array<Node> = [];
        crate.initialize.check(f,types,items,missing);
        if missing.len()!=0 { m.fail("physical lowering reads an uninitialized local"); return physical; }
        if crate.exits.leaked(f,types,items)<f.blocks.len() { m.fail("physical lowering lost a cleanup"); return physical; }
        i += 1;
    }
    return physical;
}

// A rejected proposal never changes the semantic graph. Rebuild the ABI
// from that graph, discarding the physical layout and all dependent hints.
pub fn lower(var m: Module, functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>, foreign: Array<bool>,
             views: Array<bool>, facts: Array<crate.returns.Fact>, writes: Array<crate.returns.Fact>, evidence: Evidence, var types: Registry, items: Array<ModuleDecl>): Array<Builder> {
    let output = candidate(m,functions,graphs,effects,foreign,views,facts,evidence,types,items);
    // A region always forces a new graph in candidate. Validate it before
    // publishing any body. reject also clears partial access and size hints.
    if m.error.len()==0 && m.regions.len()!=0 {
        var summary = crate.puro_fields.Summary.new();
        if m.packed.len()!=0 {
            var sink = String.new("");
            summary = crate.puro_fields.infer(sink,false,functions,output,effects,foreign,facts,writes,types,items);
        }
        if !crate.puro_regions.validate(m,functions,output,effects,types,summary) {
            if m.explain {
                m.explanation.append("PURO rejected storage for");
                var i: usize = 0;
                while i<m.regions.len() {
                    let p = m.regions[i];
                    m.explanation.append_string(crate.ir_format.fmt2(" ~:~",functions[p.id].name,crate.ir_text.number(p.root)));
                    i += 1;
                }
                m.explanation.append("\n");
            }
            m.fail("invalid storage certificate after ABI lowering");
        }
    }
    if m.error.len()==0 || (!m.tuples.active && m.reductions.len()==0 && m.loops.len()==0 && m.regions.len()==0) { return output; }
    if m.explain {
        m.explanation.append("PURO rejected physical MIR, using baseline: ");
        m.explanation.append_string(m.error);
        m.explanation.append("\n");
    }
    reject(m);
    return candidate(m,functions,graphs,effects,foreign,views,facts,evidence,types,items);
}

pub fn reject(var m: Module) {
    m.mode = 0;
    m.frames = crate.puro_frames.Slots.new();
    let logical: Array<u8> = [];
    m.logical = logical;
    m.storage.models.clear();
    m.bounds.clear();
    m.turns.clear();
    let inline: Array<bool> = [];
    let bytes: Array<u8> = [];
    let readers: Array<bool> = [];
    let streams: Array<crate.puro_stream.Stream> = [];
    let columns: Array<crate.puro_columns.Column> = [];
    let pools: Array<crate.puro_arena.Pool> = [];
    let accesses: Array<crate.puro_regions.Use> = [];
    let sized: Array<usize> = [];
    m.inline = inline;
    m.bytes = bytes;
    m.readers = readers;
    m.streams = streams;
    m.columns = columns;
    m.pools = pools;
    m.accesses = accesses;
    m.sized = sized;
    m.tuples = crate.puro_tuples.Layouts.new();
    let none: Array<usize> = [];
    m.reductions = none;
    let loops: Array<crate.puro_ranges.Plan> = [];
    m.loops = loops;
    let regions: Array<crate.puro_regions.Region> = [];
    m.regions = regions;
    let packed: Array<usize> = [];
    m.packed = packed;
    let forward: Array<crate.puro_regions.Use> = [];
    m.forward = forward;
    m.error = String.new("");
}
