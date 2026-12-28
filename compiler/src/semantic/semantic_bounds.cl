// Prove a relation between a live usize value and a stable descriptor.
// The proof never needs the size, arithmetic or copy semantics of T.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.hir.Node;
use crate.lira.Index;
use crate.puro_graph.{Graph,direct,method};
use crate.provenance.contains;
use crate.ir_module.Module;
use crate.ir_body.Body;
use crate.ir_text.number;
use crate.ir_format.{fmt1,fmt3};
use crate.nominals.Registry;
use crate.modules.ModuleDecl;

fn call(b: Block, functions: Array<Node>, op: u8, arity: usize): bool {
    return b.kind==7 && b.op==8 && b.args.len()==arity && b.target.children.len()==0 &&
           direct(b.args[0],b.args[0].slot) && method(functions[b.slot].name)==op;
}

// A place is a read-only parameter and an exact sequence of declared
// field numbers. Collect the path from leaf to root along unique loans.
// A second dereference, dynamic index or enum downcast invalidates it.
class Place {
    pub root: usize;
    pub fields: Array<usize>;
    new(root: usize) {
        self.root = root;
        let fields: Array<usize> = [];
        self.fields = fields;
    }

    pub fn bind(var self, f: Builder, g: Graph, arg: Node): bool {
        if !crate.ir_types.vector(f.locals[arg.slot].ty) { return false; }
        var k = arg.slot+0;
        var depth: usize = 0;
        while depth<16 {
            let mode = f.locals[k].flags & 3;
            if mode!=1 && !(mode==2 && self.fields.len()==1 && crate.semantic.stage()>=25 &&
                             !crate.ir_types.vector(f.locals[k].ty)) { return false; }
            if contains(f.parameters,k) && g.defs[k]==g.n {
                self.root = k+0;
                return true;
            }
            if g.defs[k]>=g.n { return false; }
            let b = f.blocks[g.defs[k]];
            if b.op!=4 || b.args.len()!=1 || b.target.children.len()!=0 { return false; }
            let a = b.args[0];
            if a.kind!=2 || a.children.len()==0 || a.children[0].kind!=1 { return false; }
            var j = a.children.len();
            while j>1 {
                j -= 1;
                if crate.semantic.stage()<13 || a.children[j].kind!=2 || self.fields.len()==16 { return false; }
                self.fields.push(a.children[j].slot+0);
            }
            k = a.slot+0;
            depth += 1;
        }
        return false;
    }

    pub fn same(self, other: Place): bool {
        if self.root!=other.root || self.fields.len()!=other.fields.len() { return false; }
        var j: usize = 0;
        while j<self.fields.len() {
            if self.fields[j]!=other.fields[j] { return false; }
            j += 1;
        }
        return true;
    }
}

fn descriptor(f: Builder, functions: Array<Node>, g: Graph, arg: Node, var root: Place): bool {
    if arg.kind!=1 || arg.children.len()!=0 { return false; }
    var k = arg.slot+0;
    var depth: usize = 0;
    while depth<16 && g.defs[k]<g.n {
        let b = f.blocks[g.defs[k]];
        if b.target.children.len()!=0 || b.args.len()!=1 || !f.locals[k].ty.equals(String.new("usize")) { return false; }
        if call(b,functions,3,1) {
            return root.bind(f,g,b.args[0]);
        }
        let a = b.args[0];
        if a.children.len()!=0 || !((b.op==1 && a.kind==1) || (b.op==2 && a.kind==2)) { return false; }
        k = a.slot+0;
        depth += 1;
    }
    return false;
}

fn length(f: Builder, functions: Array<Node>, g: Graph, arg: Node, root: Place): bool {
    var other = Place.new(f.locals.len());
    return descriptor(f,functions,g,arg,other) && root.same(other);
}

// The two immutable places have stable lengths for this invocation. Decode
// the edge condition as len(source) + slack <= len(destination). A strict
// inequality contributes one unit. An equality can be used either way.
fn relates(f: Builder, functions: Array<Node>, g: Graph, branch: usize, taken: bool,
           source: Place, destination: Place, need: u128): bool {
    let cond = f.blocks[branch].target;
    if cond.kind!=1 || cond.children.len()!=0 || !f.temporary(cond.slot) || g.defs[cond.slot]>=g.n { return false; }
    let b = f.blocks[g.defs[cond.slot]];
    if b.op!=6 || b.args.len()!=2 || b.target.children.len()!=0 || g.single(cond.slot)!=branch { return false; }
    let lt = b.name.equals(String.new("<"));
    let gt = b.name.equals(String.new(">"));
    let le = b.name.equals(String.new("<="));
    let eq = (taken && b.name.equals(String.new("=="))) || (!taken && b.name.equals(String.new("!=")));
    if !eq && !lt && !gt && !le && !b.name.equals(String.new(">=")) { return false; }
    var side: usize = 0;
    while side<2 {
        let left = side+0;
        side += 1;
        if !eq && ((lt || le)==taken)!=(left==0) { continue; }
        if !length(f,functions,g,b.args[1-left],destination) { continue; }
        let x = b.args[left];
        let slack: u128 = if !eq && (lt || gt)==taken {1} else {0};
        if slack>=need && length(f,functions,g,x,source) { return true; }
        if x.kind!=1 || x.children.len()!=0 || g.defs[x.slot]>=g.n ||
           !f.locals[x.slot].ty.equals(String.new("usize")) { continue; }
        let at = g.defs[x.slot]+0;
        let sum = f.blocks[at];
        if sum.op!=6 || sum.args.len()!=2 || !sum.name.equals(String.new("+")) ||
           sum.target.children.len()!=0 { continue; }
        var j: usize = 0;
        while j<2 {
            let offset = g.literal(f,sum.args[j],at);
            if offset>0 && (offset as u128)+slack>=need && length(f,functions,g,sum.args[1-j],source) { return true; }
            j += 1;
        }
    }
    return false;
}

// A relation must hold on every incoming path. A cycle cannot create a
// fact at its own header. Stop at writes, exits and exhausted work budgets.
fn related(f: Builder, functions: Array<Node>, g: Graph, start: usize,
           source: Place, destination: Place, need: u128): bool {
    var seen: Array<bool> = [];
    while seen.len()<g.n { seen.push(false); }
    var work: Array<usize> = [start];
    seen[start] = true;
    var i: usize = 0;
    var found = false;
    while i<work.len() {
        let at = work[i]+0;
        i += 1;
        var j = g.prev.starts[at]+0;
        if at==f.entry || j==g.prev.starts[at+1] || i>256 { return false; }
        while j<g.prev.starts[at+1] {
            let pc = g.prev.targets[j]+0;
            j += 1;
            let block = f.blocks[pc];
            if block.kind==4 {
                if block.next!=block.other && relates(f,functions,g,pc,block.next==at,source,destination,need) {
                    found = true;
                    continue;
                }
            } else if block.kind!=3 {
                if (block.kind>=6 && block.other==at) || !stable(block,functions,source.root) ||
                   !stable(block,functions,destination.root) { return false; }
            }
            if !seen[pc] { seen[pc] = true; work.push(pc); }
        }
    }
    return found;
}

fn previous(f: Builder, g: Graph, pc: usize): usize {
    let at = g.prev.starts[pc];
    if pc==f.entry || at+1!=g.prev.starts[pc+1] { return g.n; }
    let pred = g.prev.targets[at];
    if f.blocks[pred].next!=pc { return g.n; }
    return pred;
}

fn stable(b: Block, functions: Array<Node>, index: usize): bool {
    if b.kind==5 { return !contains(b.ends,index); }
    if b.kind==6 { return b.target.slot!=index; }
    if b.kind!=7 || b.target.slot==index || b.target.children.len()!=0 { return false; }
    if b.op==8 { return call(b,functions,3,1) || call(b,functions,5,2); }
    return b.op==1 || b.op==2 || b.op==4 || b.op==5 || b.op==6 || b.op==7;
}

fn unchanged(f: Builder, functions: Array<Node>, g: Graph, start: usize, end: usize, index: usize): bool {
    var at = end+0;
    var fuel: usize = 48;
    while fuel!=0 {
        let p = previous(f,g,at);
        if p==start { return true; }
        if p==g.n || !stable(f.blocks[p],functions,index) { return false; }
        at = p+0;
        fuel -= 1;
    }
    return false;
}

// Both captures must belong to this execution of the expression. Pick
// the earlier one only after proving the path between them is linear.
fn snapshot(f: Builder, functions: Array<Node>, g: Graph, var index: Index, end: usize): bool {
    if index.paired {
        if unchanged(f,functions,g,index.later,index.capture,index.second) {
            index.capture = index.later;
        } else if !unchanged(f,functions,g,index.capture,index.later,index.slot) { return false; }
        if !unchanged(f,functions,g,index.capture,end,index.second) { return false; }
    }
    return unchanged(f,functions,g,index.capture,end,index.slot);
}

fn preserves(b: Block, functions: Array<Node>, index: Index, pc: usize, writes: Array<usize>): bool {
    if writes.len()!=0 && contains(writes,pc) {
        return b.target.slot!=index.slot && (!index.paired || b.target.slot!=index.second);
    }
    return stable(b,functions,index.slot) && (!index.paired || stable(b,functions,index.second));
}

// Normalize either outcome of a comparison. For i+d <= length the access
// i+k is valid only for k < d. For a strict comparison k == d also fits.
fn guarded(f: Builder, functions: Array<Node>, g: Graph, branch: usize, taken: bool,
           index: Index, root: Place, affine: bool): bool {
    let cond = f.blocks[branch].target;
    if cond.kind!=1 || cond.children.len()!=0 || !f.temporary(cond.slot) || g.defs[cond.slot]>=g.n { return false; }
    let pc = g.defs[cond.slot];
    let b = f.blocks[pc];
    if b.op!=6 || b.args.len()!=2 || b.target.children.len()!=0 { return false; }
    let lt = b.name.equals(String.new("<"));
    let gt = b.name.equals(String.new(">"));
    let le = b.name.equals(String.new("<="));
    if !lt && !gt && !le && !b.name.equals(String.new(">=")) { return false; }
    let left: usize = if (lt || le)==taken {0} else {1};
    let strict = (lt || gt)==taken;
    if !affine && (!strict || !taken) { return false; }
    var bound = Index.new(g.n);
    if !bound.bind(f,g,b.args[left],affine) || !bound.same(index) ||
       !snapshot(f,functions,g,bound,pc) || !unchanged(f,functions,g,pc,branch,index.slot) ||
       (index.paired && !unchanged(f,functions,g,pc,branch,index.second)) { return false; }
    let wanted = (index.offset as u128)+(if strict {0 as u128} else {1 as u128});
    let supplied = bound.offset as u128;
    var source = Place.new(f.locals.len());
    if !descriptor(f,functions,g,b.args[1-left],source) { return false; }
    if source.same(root) { return supplied>=wanted; }
    if crate.semantic.stage()<24 { return false; }
    let need = if wanted>supplied {wanted-supplied} else {0 as u128};
    return related(f,functions,g,index.capture,source,root,need);
}

// Traverse the reverse CFG until every path is cut by a sufficient guard.
// The index and descriptor are fixed for the duration of this query. An
// unchanged cycle is visited once. Its incoming edges still require proof.
fn protected_paths(f: Builder, functions: Array<Node>, g: Graph, index: Index, root: Place, writes: Array<usize>): bool {
    var seen: Array<bool> = [];
    while seen.len()<g.n { seen.push(false); }
    var work: Array<usize> = [];
    work.push(index.capture);
    seen[index.capture] = true;
    var found = false;
    var i: usize = 0;
    while i<work.len() {
        let at = work[i]+0;
        i += 1;
        var j = g.prev.starts[at]+0;
        if at==f.entry || j==g.prev.starts[at+1] { return false; }
        while j<g.prev.starts[at+1] {
            let p = g.prev.targets[j]+0;
            j += 1;
            let block = f.blocks[p];
            if block.kind==4 {
                if block.next!=block.other && guarded(f,functions,g,p,block.next==at,index,root,true) {
                    found = true;
                    continue;
                }
            } else if block.kind!=3 {
                if (block.kind>=6 && block.other==at) || !preserves(block,functions,index,p,writes) { return false; }
            }
            if !seen[p] {
                seen[p] = true;
                work.push(p);
            }
        }
    }
    return found;
}

fn linear(f: Builder, functions: Array<Node>, g: Graph, index: Index, root: Place, writes: Array<usize>): bool {
    if index.offset!=0 { return false; }
    var at = index.capture+0;
    var fuel: usize = 96;
    while fuel!=0 {
        let p = previous(f,g,at);
        if p==g.n { return false; }
        let block = f.blocks[p];
        if block.kind==4 { return block.other!=at && guarded(f,functions,g,p,true,index,root,false); }
        if !preserves(block,functions,index,p,writes) { return false; }
        at = p+0;
        fuel -= 1;
    }
    return false;
}

class Access {
    pub pc: usize;
    pub depth: usize;
    pub paths: bool;
    pub paired: bool;
    pub isolated: bool;
    pub stride: bool;
    new(pc: usize, depth: usize, paths: bool, paired: bool, isolated: bool, stride: bool) {
        self.pc = pc;
        self.depth = depth;
        self.paths = paths;
        self.paired = paired;
        self.isolated = isolated;
        self.stride = stride;
    }
}

fn prove(f: Builder, functions: Array<Node>, g: Graph, pc: usize, writes: Array<usize>, var sites: Array<Access>) {
    let b = f.blocks[pc];
    var root = Place.new(f.locals.len());
    var index = Index.new(g.n);
    let affine = crate.semantic.stage()>=14;
    if !root.bind(f,g,b.args[0]) || !index.bind(f,g,b.args[1],affine) ||
       !snapshot(f,functions,g,index,pc) { return; }
    let simple = linear(f,functions,g,index,root,writes);
    if simple || (affine && protected_paths(f,functions,g,index,root,writes)) {
        sites.push(Access.new(pc,root.fields.len(),!simple,index.paired,writes.len()!=0,index.scale!=1 || index.second_scale!=1));
    }
}

fn scan(f: Builder, functions: Array<Node>, helpers: Array<u8>, var sites: Array<Access>,
        var crossed: Array<usize>) {
    if f.blocks.len()>1024 || f.locals.len()>768 || f.parameters.len()==0 { return; }
    var i: usize = 0;
    var exclusive = false;
    while i<f.parameters.len() {
        if (f.locals[f.parameters[i]].flags & 3)==2 {
            if helpers.len()==0 { return; }
            exclusive = true;
        }
        i += 1;
    }
    var reads: Array<usize> = [];
    var mutable: Array<usize> = [];
    var has_length = false;
    i = 0;
    while i<f.blocks.len() {
        let b = f.blocks[i];
        if b.kind==7 {
            if b.op==4 && (f.locals[b.target.slot].flags & 3)==2 {
                if crate.semantic.stage()<18 || mutable.len()==32 { return; }
                mutable.push(i);
            }
            if call(b,functions,3,1) { has_length = true; }
            if call(b,functions,5,2) {
                if reads.len()==32 { return; }
                reads.push(i);
            }
        }
        i += 1;
    }
    if !has_length || reads.len()==0 { return; }
    let g = Graph.new(f);
    var writes: Array<usize> = [];
    if exclusive {
        if !crate.seal_calls.independent(f,g,helpers,mutable,writes) { return; }
    } else if mutable.len()!=0 && !crate.seal.isolate(f,functions,g,mutable,helpers,writes) { return; }
    if helpers.len()!=0 {
        i = 0;
        while i<g.n {
            let b = f.blocks[i];
            if b.kind==7 && b.op==8 && b.target.children.len()==0 &&
               crate.puro_graph.method(functions[b.slot].name)==0 {
                let mask = helpers[b.slot];
                if mask==1 || mask==3 {
                    if writes.len()>=64 { return; }
                    writes.push(i+0);
                    crossed.push(i+0);
                } else if mask==5 && contains(writes,i) { crossed.push(i+0); }
            }
            i += 1;
        }
    }
    i = 0;
    while i<reads.len() {
        prove(f,functions,g,reads[i],writes,sites);
        i += 1;
    }
}

// Keep only the conditional proof families. A PC from the early graph
// must never be used on a rebuilt graph. Bits 1, 2, 4 and 8 nominate reads, folds, helpers and work lists.
pub fn candidate(f: Builder, functions: Array<Node>): u8 {
    let pending: Array<bool> = [];
    var sites: Array<Access> = [];
    let unknown: Array<u8> = [];
    var crossed: Array<usize> = [];
    scan(f,functions,unknown,sites,crossed);
    var mask: u8 = if sites.len()==0 {0} else {1};
    if crate.semantic.stage()>=25 && crate.lira.across_calls(f,functions) { mask = mask | 4; }
    // With several proved reads the first one need not belong to
    // a reduction. Nominate the family and rebind each actual access
    // independently after COLI and physical layout selection.
    if crate.semantic.stage()>=30 && sites.len()>1 && crate.semantic_values.typed_input(f) {
        mask = mask | 2;
    } else if crate.semantic.stage()>=15 && sites.len()==1 {
        var proof = crate.semantic_values.Sum.new();
        crate.semantic_values.typed(f,functions,pending,proof);
        if proof.valid && proof.access==sites[0].pc { mask = mask | 2; }
    }
    if crate.semantic.stage()>=26 && crate.lira.worklist(f,functions) { mask = mask | 8; }
    return mask;
}

pub fn select(var b: Body, var m: Module, f: Builder, functions: Array<Node>) {
    var sites: Array<Access> = [];
    var crossed: Array<usize> = [];
    let fn_id = b.index+0;
    if (m.bounds[fn_id] & 4)!=0 { scan(f,functions,m.helper_effects,sites,crossed); }
    else {
        let unknown: Array<u8> = [];
        scan(f,functions,unknown,sites,crossed);
    }
    if m.explain && (m.bounds[fn_id] & 4)!=0 {
        m.explanation.append_string(fmt3("SEAL A5 ~ independent calls=~ verified reads=~\n",functions[fn_id].name,number(crossed.len()),number(sites.len())));
    }
    var i: usize = 0;
    while i<sites.len() {
        let pc = sites[i].pc+0;
        let op = f.blocks[pc];
        let key = f.locals[op.args[0].slot].ty;
        let local = f.locals[op.target.slot];
        if m.views[op.slot] && (local.flags & 3)==1 && crate.ir_types.vector(key) &&
           crate.ir_collections.element_key(key).equals(local.ty) &&
           crate.ir_columns.lookup(m,fn_id,pc,false)==m.columns.len() &&
           crate.ir_regions.lookup(m,fn_id,pc)==m.accesses.len() {
            if m.mode==2 { b.ranges.push(pc); }
            if m.explain {
                if crate.semantic.stage()>=24 {
                    let shape = if sites[i].stride {String.new("strided")} else {String.new("unit")};
                    m.explanation.append_string(fmt3("SEAL A4 ~ verified ~ read b~\n",functions[fn_id].name,shape,number(pc)));
                }
                if sites[i].isolated {
                    m.explanation.append_string(crate.ir_format.fmt2("SEAL A2 ~ isolated private writes for read b~\n",functions[fn_id].name,number(pc)));
                }
                if sites[i].paired {
                    m.explanation.append_string(crate.ir_format.fmt2("SEAL A1 ~ proved two-index read b~\n",functions[fn_id].name,number(pc)));
                }
                if sites[i].paths {
                    m.explanation.append_string(fmt3("SEM V2 ~ proved all incoming paths at b~ element=~\n",functions[fn_id].name,number(pc),local.ty));
                }
                if sites[i].depth!=0 {
                    m.explanation.append_string(fmt3("SEM V1 ~ matched field path depth=~ at b~\n",functions[fn_id].name,number(sites[i].depth),number(pc)));
                }
                m.explanation.append_string(fmt3("SEM V0 ~ proved read b~ element=~\n",functions[fn_id].name,number(pc),local.ty));
            }
        }
        i += 1;
    }
}

// Return the original element loan. The caller still evaluates every
// operand and owns the normal projection, drop and cleanup behavior.
pub fn address(var b: Body, var m: Module, f: Builder, pc: usize, unwind: usize,
               types: Registry, items: Array<ModuleDecl>): String {
    let op = f.blocks[pc];
    let index = crate.ir_values.operand(b,m,f,op.args[1],types,items);
    let ty = crate.ir_types.physical(f.locals[op.target.slot].ty,0,types,items,m);
    if pc<b.reads.len() && b.reads[pc]<f.locals.len() {
        return b.tmp(fmt3("getelementptr ~, ptr %vec.data~, i64 ~",ty,number(b.reads[pc]),index.text));
    }
    let vec = crate.ir_values.place(b,m,f,op.args[0],unwind,types,items);
    let data = b.tmp(fmt1("load ptr, ptr ~",vec.text));
    return b.tmp(fmt3("getelementptr ~, ptr ~, i64 ~",ty,data,index.text));
}
