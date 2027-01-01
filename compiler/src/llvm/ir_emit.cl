use crate.ir_format.{fmt1,fmt2,fmt3};
// Baseline emission starts at the application roots. A function value may
// discover another reachable target during operand emission.
use core.string.String;
use crate.adapters.Symbol;
use crate.flow.{Builder,Block};
use crate.hir.Node;
use crate.source.Source;
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.ir_body.Body;
use crate.ir_aliases.Plan;
use crate.ir_types.{slot,physical,reference,declare};
use crate.ir_module.Module;
use crate.ir_values.{place,operand,load_local};
use crate.ir_text.{id,number,starts};
use crate.returns.Fact;
use crate.suspension.Evidence;

fn parameters(var m: Module, b: Body, plan: Plan, f: Builder, types: Registry, items: Array<ModuleDecl>): String {
    var args = String.new("");
    var i: usize = 0;
    while i<f.parameters.len() {
        let p = f.parameters[i];
        let local = f.locals[p];
        if i>0 { args.append(", "); }
        let size = reference(local,types);
        if crate.provenance.contains(plan.promoted,p) {
            args.append_string(fmt1("ptr noalias dereferenceable(~)",number(size)));
        } else if size!=0 { args.append_string(fmt1("ptr noalias readonly dereferenceable(~)",number(size))); }
        else {
            let name = slot(local,types,items,m);
            args.append_string(name);
            let mode = local.flags & 3;
            if crate.provenance.contains(b.reads,p) { args.append(" readonly"); }
            else if !crate.ir_types.shared_writes(m,local.ty,local.layout,types,0) {
                if mode==1 { args.append(" noalias readonly"); }
                if mode==2 { args.append(" noalias"); }
            }
        }
        args.append_string(id(" %a",p));
        i += 1;
    }
    return args;
}

fn slots(var b: Body, var m: Module, plan: Plan, f: Builder, types: Registry, items: Array<ModuleDecl>) {
    var i: usize = 0;
    while i<f.locals.len() {
        if plan.aliased(i) { i += 1; continue; }
        let ty = slot(f.locals[i],types,items,m);
        b.out.append_string(fmt2("  %l~ = alloca ~\n",number(i),ty));
        i += 1;
    }
    i = 0;
    while i<plan.roots.len() {
        if plan.aliased(i) {
            b.out.append_string(fmt2("  %l~ = getelementptr inbounds i8, ptr ~, i64 0\n",number(i),plan.binding(i)));
        }
        i += 1;
    }
    i = 0;
    while i<f.parameters.len() {
        let p = f.parameters[i];
        if plan.aliased(p) { i += 1; continue; }
        let local = f.locals[p];
        let ty = slot(local,types,items,m);
        if reference(local,types)!=0 {
            b.out.append_string(fmt3("  %copy~ = load ~, ptr %a~\n",number(p),ty,number(p)));
            b.store(ty,id("%copy",p),id("%l",p));
        } else { b.store(ty,id("%a",p),id("%l",p)); }
        i += 1;
    }
    i = 0;
    while i<f.parameters.len() {
        let local = f.parameters[i];
        if b.drops[local]!=0 { crate.ir_cleanup.initialize(b,local); }
        i += 1;
    }
    if m.storage.leases.len()!=0 { crate.puro_lifetimes.slots(b,m); }
    crate.ir_reads.entry(b,f);
    b.jump(f.entry);
}

fn instruction(var b: Body, var m: Module, plan: Plan, graphs: Array<Builder>, effects: Array<bool>, f: Builder, pc: usize, ret: String, types: Registry, items: Array<ModuleDecl>, scoped: bool, lease_id: usize, functions: Array<Node>) {
    let block = f.blocks[pc];
    let kind = block.kind;
    b.out.append_string(id("b",pc));
    b.out.append(":\n");
    if crate.puro_snapshots.skip(m,b.index,pc) {
        // A proven copy setter returns unit and owns no call arguments.
        b.store(String.new("i8"),String.new("0"),id("%l",block.target.slot));
        let variant = m.storage.snapshots[m.storage.snapshot_variant-1];
        if !variant.writeback { b.jump(block.next); return; }
        // M15 proves equal bytes and length. Only bypass the setter when
        // copy() also preserves capacity. Empty, leased and spare buffers
        // still follow the original assignment and cleanup paths.
        let field = variant.field+0;
        let row = place(b,m,f,block.args[0],f.blocks.len()+pc,types,items);
        let addr = b.tmp(fmt3("getelementptr ~, ptr ~, i32 0, i32 ~",row.ty,row.text,number(field)));
        let vector = String.new("{ ptr, i64, i64 }");
        let saved = b.load(vector,addr);
        let len = b.extract(vector,saved,1);
        let cap = b.extract(vector,saved,2);
        let exact = b.tmp(fmt2("icmp eq i64 ~, ~",cap,len));
        let owned = b.tmp(fmt1("icmp sgt i64 ~, 0",cap));
        let unchanged = b.tmp(fmt2("and i1 ~, ~",exact,owned));
        let fallback = id("writeback_fallback",pc);
        b.branch(unchanged,id("b",block.next),fallback);
        b.out.append_string(fallback);
        b.out.append(":\n");
    }
    if lease_id!=0 && crate.ir_buffers.redirect(b,f,pc,m.storage.transfers[lease_id-1]) { return; }
    if pc<plan.skip.len() && plan.skip[pc] { b.jump(block.next); return; }
    if kind==1 { crate.ir_pool.retire(b,m); }
    if kind==0 { b.out.append("  unreachable\n"); }
    else if kind==1 && b.frame!=0 { b.out.append("  store i1 true, ptr %fault\n  ret i32 0\n"); }
    else if kind==1 { b.out.append_string(fmt1("  store i1 true, ptr %fault\n  ret ~ zeroinitializer\n",ret)); }
    else if kind==2 {
        let arg = block.target;
        let result = if arg.kind==2 && arg.children.len()==1 && arg.children[0].kind==1 {
            load_local(b,m,f,arg.slot,types,items)
        } else { operand(b,m,f,arg,types,items) };
        crate.ir_pool.retire(b,m);
        if b.frame!=0 { b.out.append_string(fmt2("  store ~ ~, ptr %result\n  ret i32 0\n",ret,result.text)); }
        else { b.out.append_string(fmt2("  ret ~ ~\n",ret,result.text)); }
    } else if kind==3 && pc<b.tags.len() && b.tags[pc]!=0 {
        b.out.append_string(fmt2("  br label %b~, !llvm.loop !~\n",number(block.next),number(b.tags[pc]-1)));
    } else if kind==4 && crate.puro_conditional.branch(b,pc) { b.jump(block.next); }
    else if kind==4 {
        let test = operand(b,m,f,block.target,types,items);
        b.branch(test.text,id("b",block.next),id("b",block.other));
    } else if kind==5 {
        if scoped { crate.ir_regions.end_scope(b,m,block.ends); }
        if b.frame!=0 && f.blocks[block.next].kind==1 { crate.ir_frames.drain_linked(b,f,pc); }
        crate.ir_cleanup.end_storage(b,f,block);
    }
    else if kind==6 || kind==7 {
        let unwind = f.blocks.len()+pc;
        let dest = place(b,m,f,block.target,unwind,types,items);
        if kind==7 {
            let element = if block.target.children.len()!=0 {crate.ir_fields.element_slot(b,pc)} else {String.new("")};
            if b.frame!=0 && element.len()!=0 && block.op==8 && effects[block.slot] {
                m.fail("suspended element replacement requires staged writeback");
                return;
            }
            if b.frame!=0 && crate.ir_frames.suspend_call(b,m,graphs,effects,pc,dest.text,types,items) { return; }
            if crate.ir_copy.copy_block(b,m,f,block,dest,unwind,types,items) {
                b.jump(block.next);
                return;
            }
            crate.ir_regions.prepare(b,m,pc);
            crate.ir_pool.prepare(b,m,pc,unwind);
            let access = crate.ir_regions.lookup(m,b.index,pc);
            if access<m.accesses.len() && m.accesses[access].kind==10 {
                b.out.append("  store i64 0, ptr %sem.aggregate\n");
            }
            let sum = crate.ir_loops.sum_at(b,pc);
            let packed = crate.ir_columns.load(b,m,f,pc,dest.ty);
            let term = crate.puro_conditional.term(b,m,f,pc,dest.ty,types,items);
            let value = if packed.len()!=0 {packed}
            else if term.len()!=0 {term}
            else if access<m.accesses.len() && m.accesses[access].kind!=4 && m.accesses[access].kind!=10 { crate.ir_regions.operation(b,m,f,pc,access,types,items) }
            else if sum<b.sums.len() { crate.ir_loops.emit(b,sum) }
            else if b.ranges.len()!=0 && crate.provenance.contains(b.ranges,pc) {
                crate.semantic_bounds.address(b,m,f,pc,unwind,types,items)
            } else if pc<b.reads.len() && b.reads[pc]<f.locals.len() {
                crate.ir_reads.read(b,m,f,pc,unwind,types,items)
            } else if m.mode==2 && block.op==8 && crate.puro_models.stage()>=3 && b.frame==0 && m.variant==0 && lease_id==0 &&
                      crate.puro_models.allowed(m,b.index,4) && crate.puro_models.field_read(f,block,functions,m) {
                crate.puro_models.read(b,m,f,pc,unwind,types,items)
            } else { crate.ir_expr.operation(b,m,f,block,dest.ty,unwind,types,items) };
            if block.op==3 { crate.ir_fields.forget(b,m,f,pc,types,items); }
            let local = block.target.slot;
            if block.target.children.len()==0 && b.drops[local]!=0 {
                crate.ir_cleanup.consumed(b,block);
                crate.ir_cleanup.replace(b,local,dest.ty,value,block.op!=14 || m.tracked(f.locals[local].ty,f.locals[local].layout)!=0,unwind);
            }
            if block.target.children.len()!=0 && b.writes.len()!=0 {
                crate.ir_cleanup.consumed(b,block);
                if crate.ir_fields.replace(b,pc,dest,value,element,unwind) { b.jump(block.next); return; }
            }
            if m.mode==2 && block.op==1 && block.target.children.len()!=0 &&
               (dest.ty.equals(String.new("i1")) || crate.puro_models.stage()>=11) &&
               crate.puro_models.allowed(m,b.index,2) &&
               b.frame==0 && m.variant==0 && m.packed.len()==0 && crate.puro_models.stage()>=2 &&
               crate.puro_models.changed(b,m,f,block,functions,dest.ty,dest.text,value,pc,types) {
                b.jump(block.next);
                return;
            }
            b.store(dest.ty,value,dest.text);
            if m.storage.leases.len()!=0 && m.variant==0 && lease_id==0 && b.frame==0 {
                crate.puro_lifetimes.attach(b,m,pc,dest);
            }
            if block.op!=8 && m.packed.len()!=0 { crate.ir_columns.scatter(b,m,f,pc,types,items); }
        }
        b.jump(block.next);
    } else { b.jump(block.next); }
}

fn function(var m: Module, index: usize, plan: Plan, graphs: Array<Builder>, effects: Array<bool>, root: bool, symbols: Array<Symbol>, link: usize,
            functions: Array<Node>, facts: Array<Fact>, writes: Array<Fact>,
            types: Registry, items: Array<ModuleDecl>, sources: Array<Source>, lease_id: usize) {
    let f = graphs[index];
    var b = Body.new();
    b.index = index;
    b.glue_start = m.may_fault.len()+m.observers.keys.len();
    var i: usize = 0;
    while i<f.locals.len() {
        let key = f.locals[i].ty;
        let direct = m.layout_drop(key,f.locals[i].layout);
        if direct!=0 && direct<=b.glue_start { m.pending.push(direct-1); }
        let owned = (f.locals[i].flags & 3)==0;
        let drop_id = if owned {crate.ir_composite.resolve(m,key,f.locals[i].layout,types,items)} else {0};
        b.drops.push(if owned {drop_id} else {0});
        if owned && drop_id!=0 { b.resources = true; }
        i += 1;
    }
    i = 0;
    while i<f.blocks.len() {
        let block = f.blocks[i];
        if block.kind==7 && (block.op==8 || block.op==19) && !crate.ir_regions.skip(m,index,i) { m.pending.push(block.slot); }
        i += 1;
    }
    crate.puro_conditional.select(m,b,functions[index].name,f);
    let initializing = crate.construction_state.method(functions[index].name,String.new("$init"));
    crate.ir_fields.analyze(b,m,f,initializing,types,items);
    crate.ir_partial.analyze(b,m,f,types,items);
    // Only the private, bundled core.sync intrinsic gets a whole-vector
    // ownership transfer. Ordinary C buffer loans still expose bytes only.
    if starts(functions[index].name,"$core_sync_exchange") {
        m.runtime = true;
        m.declare(String.new("declare i32 @clust_std_exchange_v1(ptr, i64, i32)"));
        m.body.append_string(fmt1("define internal i32 @clust.f~(ptr noalias %fault, ptr %slot, i64 %id, i32 %op) {\n  %r = call i32 @clust_std_exchange_v1(ptr %slot, i64 %id, i32 %op)\n  ret i32 %r\n}\n",number(index)));
        return;
    }
    if link<symbols.len() && !symbols[link].is_export {
        crate.ir_foreign.wrapper(m,index,f,symbols[link],types,items);
        return;
    }
    i = 0;
    while i<f.locals.len() && m.error.len()==0 {
        let local = f.locals[i];
        declare(local.ty,local.layout,types,items,m);
        i += 1;
    }
    let ret = if m.views[index] {String.new("ptr")} else {physical(f.result,f.layout,types,items,m)};
    let trials: u8 = if m.mode==2 && !effects[index] && m.variant==0 {crate.puro_trials.flags()} else {0};
    if effects[index] {
        if link<symbols.len() { m.fail("unsupported root frame ABI"); return; }
        if b.constructed.len()!=0 { m.fail("a suspending constructor needs field cleanup in its frame"); return; }
        b.frame = index+1;
        crate.ir_frames.header(b,m,f,index,root,ret,types,items);
    } else {
        if !m.views[index] { crate.ir_reads.analyze(b,m,f,functions,facts,writes,types,items); }
        let args = parameters(m,b,plan,f,types,items);
        if link<symbols.len() { crate.ir_foreign.export_c(m,index,f,symbols[link].symbol,args,ret,lease_id!=0); }
        b.out.append_string(fmt2("define internal ~ @clust.f~",ret,number(index)));
        if m.variant!=0 {
            let c = m.columns[m.variant-1];
            b.out.append_string(crate.ir_columns.suffix(c.owner,c.readers[m.reader].pc));
        }
        if lease_id!=0 { b.out.append(".buffers"); }
        if m.storage.snapshot_variant!=0 { b.out.append_string(crate.puro_snapshots.suffix(m.storage.snapshot_variant-1)); }
        b.out.append("(ptr noalias %fault");
        if lease_id!=0 { b.out.append(", ptr %frame"); }
        if args.len()!=0 { b.out.append(", "); b.out.append_string(args); }
        b.out.append(")");
        let packed: usize = if (trials & 8)!=0 && !m.views[index] {
            crate.puro_packed.width(f,functions,m)
        } else {0};
        if packed!=0 || (index<m.inline.len() && m.inline[index]) { b.out.append(" alwaysinline"); }
        b.out.append(" {\nentry:\n");
        if m.mode==2 && crate.puro_models.stage()!=0 && packed==0 && !m.views[index] && m.variant==0 && lease_id==0 && plan.roots.len()==0 && !initializing {
            if crate.puro_models.stage()>=9 && !effects[index] {
                crate.puro_digits.emit(b,m,f,functions);
            }
            if crate.puro_models.allowed(m,index,1) { crate.puro_models.setter(b,m,f,functions,types); }
            if crate.puro_models.stage()>=3 && crate.puro_models.allowed(m,index,1) { crate.puro_models.forward(b,m,f,functions); }
        }
        if packed!=0 { crate.puro_packed.emit(b.out,m,f,packed,functions[index].name); }
        i = 0;
        while i<m.identities.len() {
            if m.identities[i].function==index {
                let pc = m.identities[i].pc+0;
                let local = f.locals[f.blocks[pc].target.slot];
                let ty = physical(local.ty,local.layout,types,items,m);
                b.out.append_string(fmt2("  %puro.identity~ = alloca ~.payload\n",number(pc),ty));
                b.identities.push(pc);
            }
            i += 1;
        }
        if m.mode==2 && m.checked && index<m.logical.len() &&
           (if crate.semantic.stage()>=8 {(m.logical[index] & 4)!=0} else {m.logical[index]==3}) &&
           !effects[index] && !m.views[index] && m.variant==0 && plan.roots.len()==0 &&
           crate.semantic.stage()>=5 {
            crate.semantic_dense.select(m,index,functions,f,graphs,effects);
        }
        if m.mode!=0 && m.checked && index<m.bounds.len() && (m.bounds[index] & 8)!=0 &&
           !m.views[index] && lease_id==0 && plan.roots.len()==0 &&
           crate.seal.closed(effects[index],facts[index],writes[index]) {
            crate.frontier.select(b,m,functions,graphs,types,items);
        }
        crate.ir_regions.slots(b,m,f);
        crate.ir_pool.slots(b,m);
        crate.ir_columns.slots(b,m,f,types,items);
        if index<m.bytes.len() && m.bytes[index]!=0 {
            let code = m.bytes[index]+0;
            if code!=crate.puro_bytes.select(functions[index].name,f,functions,m.views) {
                m.fail("invalid PURO byte operation");
                return;
            }
            crate.puro_bytes.emit(b.out,m,f,code);
            if code<=3 {
                m.body.append_string(b.out);
                m.body.append("}\n");
                return;
            }
        }
        crate.ir_weak.receiver(b,m,f,types,items);
        crate.ir_shared.scratch(b,m,f);
        crate.ir_partial.allocate(b);
        crate.ir_fields.allocate(b);
        crate.ir_cleanup.allocate(b);
        slots(b,m,plan,f,types,items);
        if !m.checked { crate.ir_loops.analyze(b,m,f,functions,types); }
        else { crate.puro_ranges.hint(m,b,f,index); }
    }
    var fragments = crate.arco.Composition.new();
    var redirect = f.blocks.len();
    var emitted = false;
    if m.mode!=0 && m.checked && index<m.bounds.len() && (m.bounds[index] & 7)!=0 &&
       !m.views[index] && m.variant==0 && plan.roots.len()==0 &&
       crate.seal.closed(effects[index],facts[index],writes[index]) {
        crate.semantic_bounds.select(b,m,f,functions);
        if m.mode==2 && (m.bounds[index] & 2)!=0 && b.ranges.len()!=0 && !b.resources {
            crate.semantic_typed.select(b,m,f,functions,graphs,types,items,fragments);
            emitted = fragments.starts.len()!=0;
        }
    }
    // A logical summary may only nominate a region. Reprove the actual
    // post-ABI graph before redirecting each preheader to a guarded plan.
    if !emitted && m.mode==2 && m.checked && index<m.logical.len() && m.logical[index]!=0 &&
       !effects[index] && !m.views[index] && m.variant==0 && plan.roots.len()==0 &&
       f.parameters.len()==1 && f.result.equals(String.new("u64")) && crate.semantic_match.input(f) {
        let stage = crate.semantic.stage();
        if stage>=3 && (if stage>=8 {(m.logical[index] & 2)!=0} else {m.logical[index]==2}) { crate.semantic_records.select(b,m,graphs,functions,fragments); }
        if !fragments.closed && stage>=2 && (if stage>=8 {(m.logical[index] & 1)!=0} else {m.logical[index]==1}) { crate.semantic_fold.select(b,m,f,functions,fragments); }
        if fragments.starts.len()==0 && stage>=9 && (m.logical[index] & 16)!=0 && (trials & 5)!=0 {
            redirect = crate.semantic_values.select(b,m,f,functions,trials);
            emitted = redirect!=f.blocks.len();
        }
    }
    if fragments.starts.len()!=0 {
        fragments.explain(m,functions[index].name);
        if crate.semantic.stage()>=30 { emitted = true; }
    }
    i = 0;
    while i<f.blocks.len() && m.error.len()==0 {
        if i==redirect || (fragments.starts.len()!=0 && crate.provenance.contains(fragments.starts,i)) { i += 1; continue; }
        if !emitted && m.mode==2 && b.frame==0 && m.variant==0 && lease_id==0 && f.blocks[i].kind==3 &&
           f.parameters.len()==3 && crate.puro_models.stage()!=0 && crate.puro_models.allowed(m,b.index,64) && plan.roots.len()==0 &&
           crate.puro_models.materialize(b,m,f,functions,i) {
            emitted = true;
        } else if !emitted && (trials & 5)!=0 && f.blocks[i].kind==3 &&
           crate.puro_trials.reduction(b,m,f,functions,plan,i,trials) {
            emitted = true;
        } else { instruction(b,m,plan,graphs,effects,f,i,ret,types,items,(trials & 16)!=0,lease_id,functions); }
        i += 1;
    }
    if b.frame!=0 && m.error.len()==0 { crate.ir_frames.commits(b,m,f,types,items); }
    i = 0;
    while i<f.blocks.len() && m.error.len()==0 {
        let block = f.blocks[i];
        if block.kind==6 || block.kind==7 {
            let detail = block.op==6 && block.name.equals(String.new("assert_disjoint"));
            let site = m.reserve_site(block.span,detail);
            b.out.append_string(fmt2("b~:\n  call void @clust.fault(ptr @clust.site.~)\n",number(f.blocks.len()+i),number(site)));
            b.jump(block.other);
        }
        i += 1;
    }
    m.body.append_string(b.out);
    m.body.append("}\n");
}

pub fn emit(var m: Module, functions: Array<Node>, graphs: Array<Builder>, facts: Array<Fact>, writes: Array<Fact>, effects: Array<bool>,
            evidence: Evidence, var types: Registry, items: Array<ModuleDecl>, symbols: Array<Symbol>, sources: Array<Source>) {
    let count = graphs.len();
    var entry = count;

    var foreign: Array<bool> = [];
    var links: Array<usize> = [];
    var views: Array<bool> = [];
    var i: usize = 0;
    while i<count {
        let name = functions[i].name;
        if crate.construction_state.method(name,String.new("$drop")) && graphs[i].parameters.len()>0 {
            m.drop_keys.push(crate.expressions.copy_name(graphs[i].locals[graphs[i].parameters[0]].ty));
            m.drop_layouts.push(graphs[i].locals[graphs[i].parameters[0]].layout+0);
            m.drop_ids.push(i+1);
        }
        if name.equals(String.new("main")) { entry = i; }
        let link = crate.ir_foreign.lookup(name,symbols);
        links.push(link);
        foreign.push(link<symbols.len());
        views.push(facts[i].origins.len()!=0);
        if link<symbols.len() && symbols[link].is_export { m.pending.push(i); }

        i += 1;
    }
    crate.ir_weak.discover(m,graphs,types);
    crate.puro.prepare(m,entry,functions,graphs,effects,foreign,views,facts,writes,types,items);
    if entry<count {
        if m.pending.len()!=0 { m.fail("combined executable and C exports require separate fault conventions"); return; }
        m.pending.push(entry);
    }
    if m.pending.len()==0 {
        i = 0;
        while i<count { m.pending.push(i); i += 1; }
    }
    let physical = crate.ir_abi.lower(m,functions,graphs,effects,foreign,views,facts,writes,evidence,types,items);
    if m.error.len()!=0 { return; }
    crate.seal_calls.prepare(m,functions,graphs,physical,effects,foreign,views,facts,writes);
    // Export only the intersection of verified and physical facts. The
    // owner must still check transfer completion and its local work budget.
    i = 0;
    while m.mode!=0 && i<count {
        let link = links[i];
        if link<symbols.len() && symbols[link].is_export {
            let symbol = symbols[link].symbol;
            if m.checked && m.turns.len()==count && m.turns[i]!=0 {
                crate.seal.service(m,i,functions,graphs,physical,effects,facts,writes,links,symbols);
            }
            var reason = crate.ir_effects.resume_rejection(graphs[i],effects[i],views[i]);
            if reason.len()==0 && physical.len()!=0 {
                reason = crate.ir_effects.resume_rejection(physical[i],effects[i],views[i]);
            }
            if reason.len()==0 {
                if m.mode==2 { m.declare(fmt1("; clust.puro.resume.v1 @~",symbol)); }
                if m.explain {
                    m.explanation.append_string(fmt1("PURO ~ resume eligible (bounded scalar leaf)\n",symbol));
                }
            } else if m.explain {
                m.explanation.append_string(fmt2("PURO ~ resume queued (~)\n",symbol,reason));
            }
        }
        i += 1;
    }
    if physical.len()==0 {
        generate(m,entry,functions,graphs,facts,writes,effects,foreign,views,links,types,items,symbols,sources);
    } else {
        generate(m,entry,functions,physical,facts,writes,effects,foreign,views,links,types,items,symbols,sources);
    }
}

fn generate(var m: Module, entry: usize, functions: Array<Node>, graphs: Array<Builder>, facts: Array<Fact>,
            writes: Array<Fact>, effects: Array<bool>, foreign: Array<bool>, views: Array<bool>, links: Array<usize>,
            types: Registry, items: Array<ModuleDecl>, symbols: Array<Symbol>, sources: Array<Source>) {
    let count = graphs.len();
    var seen: Array<bool> = [];
    while seen.len()<count { seen.push(false); }
    m.may_fault = crate.ir_effects.may_fault(functions,graphs,types,effects,foreign,views,m.checked);
    let plans = crate.ir_aliases.plan(graphs,types,effects,foreign);
    m.workers = crate.ir_worker.select(graphs,types,effects,foreign,views);
    m.views = views;
    if m.mode==2 {
        crate.puro_network.extend(m,functions,graphs,effects,foreign,types);
        crate.puro_arena.select(m,functions,graphs);
    }
    crate.puro_identity.select(m,functions,graphs,foreign,effects,facts,writes,types,items);
    if m.mode==2 && crate.puro_models.stage()>=11 { crate.seal.models(m,functions,graphs,effects,foreign); }
    if m.mode==2 && crate.puro_models.stage()>=6 && m.storage.transfers.len()==0 {
        crate.puro_lifetimes.select(m,functions,graphs,effects,foreign,plans,types);
        if crate.puro_models.stage()>=8 { crate.puro_text.select(m,functions,graphs,effects,foreign); }
        if crate.puro_models.stage()>=10 { crate.puro_slots.select(m,functions,graphs,types); }
    }
    if m.mode==2 && crate.puro_models.stage()>=14 && m.storage.transfers.len()==0 {
        crate.puro_snapshots.select(m,functions,graphs,effects,foreign,plans,types);
    }
    var i: usize = 0;
    while i<count { m.resumable.push(effects[i]==true); i += 1; }
    while (m.pending.len()!=0 || m.required.len()!=0 || m.variants.len()!=0) && m.error.len()==0 {
        m.variant = 0;
        if m.pending.len()==0 && m.required.len()==0 {
            let last = m.variants.len()-1;
            let col = m.variants[last].pc+0;
            let reader = m.variants[last].slot+0;
            let id = m.columns[col].readers[reader].target+0;
            m.variants.pop();
            m.variant = col+1;
            m.reader = reader;
            m.pending.push(id);
        }
        if m.pending.len()==0 {
            let last = m.required[m.required.len()-1]+0;
            m.required.pop();
            m.pending.push(last);
        }
        let target = m.pending[m.pending.len()-1];
        m.pending.pop();
        if seen[target] && m.variant==0 { continue; }
        seen[target] = true;
        let body = graphs[target];
        var local: usize = 0;
        while local<body.locals.len() {
            if effects[target] {
                declare(body.locals[local].ty,body.locals[local].layout,types,items,m);
                if m.error.len()!=0 { return; }
            }
            local += 1;
        }
        if crate.ir_collections.native_method(functions[target].name) {
            crate.ir_collections.vector(m,target,functions[target].name,graphs[target],types,items);
            continue;
        }
        if starts(functions[target].name,"$core_string.") && crate.ir_string.define(m,target,functions[target].name) { continue; }
        function(m,target,plans[target],graphs,effects,target==entry,symbols,links[target],functions,facts,writes,types,items,sources,0);
        if m.variant==0 && links[target]>=symbols.len() {
            var v: usize = 0;
            while v<m.storage.snapshots.len() {
                if m.storage.snapshots[v].target==target {
                    m.storage.snapshot_variant = v+1;
                    function(m,target,plans[target],graphs,effects,false,symbols,links[target],functions,facts,writes,types,items,sources,0);
                    m.storage.snapshot_variant = 0;
                }
                v += 1;
            }
        }
        if m.variant==0 && links[target]<symbols.len() {
            var j: usize = 0;
            while j<m.storage.transfers.len() {
                if m.storage.transfers[j].root==target {
                    function(m,target,plans[target],graphs,effects,false,symbols,links[target],functions,facts,writes,types,items,sources,j+1);
                }
                j += 1;
            }
        }
    }
    crate.ir_types.finish(m,types);
    m.flush_sites(sources);
    if entry<count && m.error.len()==0 { crate.ir_foreign.entry(m,entry,graphs[entry],types,items); }
}
