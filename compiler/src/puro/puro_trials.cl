// Late PURO rules inspect the final physical MIR, after view and ABI validation.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.hir.Node;
use crate.puro_graph.{Graph,direct,method};
use crate.ir_module.Module;
use crate.ir_aliases.Plan;
use crate.ir_body.Body;
use crate.ir_format.{fmt1,fmt2,fmt3};
use crate.ir_text.{id,number};

extern "C" fn frontend_puro_trials(): i32;

pub fn flags(): u8 {
    unsafe* { return frontend_puro_trials() as u8; }
}

fn local(a: Node, slot: usize): bool {
    return a.kind==1 && a.slot==slot && a.children.len()==0;
}

fn read(b: Block, k: usize): bool {
    return b.op==2 && b.args.len()==1 && b.args[0].kind==2 &&
           b.args[0].slot==k && b.args[0].children.len()==0;
}

fn operation(b: Block, op: str, a: usize, c: usize): bool {
    return b.op==6 && b.args.len()==2 && b.name.equals(String.new(op)) &&
           local(b.args[0],a) && local(b.args[1],c);
}

// A sound read of the seed requires a dominating assignment, even for
// zero-trip loops. Stop at joins, storage ends and projected writes.
fn initialized(f: Builder, g: Graph, pre: usize, slot: usize): bool {
    var pc = pre;
    var fuel: usize = 64;
    while fuel>0 && pc!=f.entry && g.prev.starts[pc]+1==g.prev.starts[pc+1] {
        fuel -= 1;
        let pred = g.prev.targets[g.prev.starts[pc]];
        let b = f.blocks[pred];
        if b.next!=pc || b.kind==4 || b.kind<3 { return false; }
        if b.kind==5 && crate.provenance.contains(b.ends,slot) { return false; }
        if b.kind==7 && b.target.slot==slot { return b.target.children.len()==0 && b.op==1; }
        pc = pred;
    }
    return false;
}

// Recognize one closed, side-effect-free byte fold. Apart from the counter
// and accumulator, each definition has a single use inside this iteration.
// The normal branch sequence is index, borrow, length, comparison, branch,
// accumulator, borrow, index, at, read, widen, add, index, one, increment.
pub fn reduction(var b: Body, var m: Module, f: Builder, functions: Array<Node>,
                 plan: Plan, pre: usize, trials: u8): bool {
    if !m.checked || f.blocks.len()>1024 || f.locals.len()>1024 { return false; }
    let head = f.blocks[pre].next;
    if f.blocks[head].kind!=7 || f.blocks[head].op!=2 { return false; }
    var path: Array<usize> = [];
    var pc = head;
    var branch = f.blocks.len();
    var fuel: usize = 48;
    while fuel>0 {
        fuel -= 1;
        let block = f.blocks[pc];
        if block.kind==3 { break; }
        if block.kind==7 && block.target.children.len()==0 && block.args.len()>0 {
            path.push(pc);
        } else if block.kind==4 && path.len()==4 && branch==f.blocks.len() {
            branch = pc;
        } else if block.kind==5 {
            var j: usize = 0;
            while j<block.ends.len() {
                if b.drops[block.ends[j]]!=0 { return false; }
                j += 1;
            }
        } else if block.kind!=6 || block.target.children.len()!=0 { return false; }
        pc = block.next;
    }
    if path.len()!=14 || branch==f.blocks.len() || f.blocks[pc].kind!=3 ||
       f.blocks[pc].next!=head || pc==pre { return false; }
    var slots: Array<usize> = [];
    var i: usize = 0;
    while i<path.len() { slots.push(f.blocks[path[i]].target.slot); i += 1; }
    let index = slots[13];
    let acc = slots[10];
    let src = f.blocks[path[1]].args[0];
    let root = src.slot;
    if src.kind!=2 || f.blocks[path[1]].op!=4 || f.blocks[path[5]].op!=4 ||
        !f.locals[root].ty.equals(String.new("$core_vec<u8>")) ||
        !f.locals[index].ty.equals(String.new("usize")) || !f.locals[acc].ty.equals(String.new("u64")) ||
        (f.locals[index].flags & 3)!=0 || (f.locals[acc].flags & 3)!=0 ||
        plan.aliased(index) || plan.aliased(acc) || index==acc { return false; }
    let src2 = f.blocks[path[5]].args[0];
    if src2.kind!=2 || src2.slot!=root || src2.children.len()!=src.children.len() { return false; }
    let length = f.blocks[path[2]];
    let at = f.blocks[path[7]];
    let widened = f.blocks[path[9]];
    let one = f.blocks[path[12]];
    if !read(f.blocks[path[0]],index) || !read(f.blocks[path[4]],acc) ||
       !read(f.blocks[path[6]],index) || !read(f.blocks[path[11]],index) ||
       length.op!=8 || length.args.len()!=1 || method(functions[length.slot].name)!=3 ||
       !direct(length.args[0],slots[1]) || !operation(f.blocks[path[3]],"<",slots[0],slots[2]) ||
       !local(f.blocks[branch].target,slots[3]) ||
       at.op!=8 || at.args.len()!=2 || method(functions[at.slot].name)!=5 || !m.views[at.slot] ||
       !direct(at.args[0],slots[5]) || !local(at.args[1],slots[6]) ||
       f.blocks[path[8]].op!=2 || !direct(f.blocks[path[8]].args[0],slots[7]) ||
       widened.op!=7 || !local(widened.args[0],slots[8]) || !widened.name.equals(String.new("u64")) ||
       !operation(f.blocks[path[10]],"+",slots[4],slots[9]) ||
       one.op!=1 || one.args[0].kind!=3 || one.args[0].bits!=1 ||
       !operation(f.blocks[path[13]],"+",slots[11],slots[12]) { return false; }
    let g = Graph.new(f);
    if !initialized(f,g,pre,index) || !initialized(f,g,pre,acc) { return false; }
    i = 0;
    while i<path.len() {
        let k = slots[i];
        if b.drops[k]!=0 || (path[i]<plan.skip.len() && plan.skip[path[i]]) { return false; }
        if i!=10 && i!=13 && (g.defs[k]!=path[i] || g.single(k)==g.n || plan.aliased(k)) { return false; }
        i += 1;
    }
    var input = String.new("");
    if direct(src,root) && direct(src2,root) && (f.locals[root].flags & 3)==1 {
        input = String.new("%sum.view");
    } else if src.children.len()==0 {
        let first = crate.ir_regions.lookup(m,b.index,path[1]);
        let second = crate.ir_regions.lookup(m,b.index,path[5]);
        if first>=m.accesses.len() || second>=m.accesses.len() ||
           m.accesses[first].kind!=1 || m.accesses[second].kind!=1 ||
           m.accesses[first].root!=root || m.accesses[second].root!=root { return false; }
        input = id("%puro.view",root);
    } else { return false; }
    b.out.append_string(fmt1("b~:\n",number(pre)));
    if src.children.len()!=0 {
        b.out.append_string(fmt1("  %sum.view = load ptr, ptr %l~\n",number(root)));
    }
    let fn_id = b.index+0;
    emit(b,m,head,index,acc,input,trials,functions[fn_id].name);
    return true;
}

pub fn emit(var b: Body, var m: Module, head: usize, index: usize, acc: usize,
        input: String, trials: u8, name: String) {
    if m.explain { m.explanation.append_string(fmt1("PURO ~ T1 bounded byte sum\n",name)); }
    // A nonzero seed or a length above floor(UINT64_MAX/255) keeps every
    // original overflow edge. The fast path never reads past the descriptor.
    b.out.append_string(fmt2("  %sum.start = load i64, ptr %l~\n  %sum.seed = load i64, ptr %l~\n",number(index),number(acc)));
    b.out.append_string(fmt1("  %sum.lp = getelementptr { ptr, i64, i64 }, ptr ~, i32 0, i32 1\n",input));
    b.out.append("  %sum.n = load i64, ptr %sum.lp\n  %sum.empty = or i64 %sum.seed, %sum.start\n  %sum.zero = icmp eq i64 %sum.empty, 0\n  %sum.safe = icmp ule i64 %sum.n, 72340172838076673\n  %sum.bound = and i1 %sum.zero, %sum.safe\n  %sum.any = icmp ne i64 %sum.n, 0\n  %sum.fast = and i1 %sum.bound, %sum.any\n");
    b.out.append_string(fmt2("  br i1 %sum.fast, label %sum.init, label %b~\nsum.init:\n  %sum.data = load ptr, ptr ~\n",number(head),input));
    if (trials & 4)!=0 {
        if m.explain { m.explanation.append_string(fmt1("PURO ~ T3 vector byte sum with scalar tail\n",name)); }
        let selected = crate.semantic.stage()<8 || (b.index<m.logical.len() && (m.logical[b.index] & 8)!=0);
        vector(b.out,m,selected);
    } else {
        b.out.append("  br label %sum.loop\nsum.loop:\n  %sum.i = phi i64 [0, %sum.init], [%sum.next, %sum.loop]\n  %sum.a = phi i64 [0, %sum.init], [%sum.r, %sum.loop]\n  %sum.p = getelementptr i8, ptr %sum.data, i64 %sum.i\n  %sum.x = load i8, ptr %sum.p\n  %sum.y = zext i8 %sum.x to i64\n  %sum.r = add i64 %sum.a, %sum.y\n  %sum.next = add i64 %sum.i, 1\n  %sum.done = icmp eq i64 %sum.next, %sum.n\n  br i1 %sum.done, label %sum.end, label %sum.loop\nsum.end:\n");
    }
    b.out.append_string(fmt3("  store i64 %sum.r, ptr %l~\n  store i64 %sum.n, ptr %l~\n  br label %b~\n",number(acc),number(index),number(head)));
}

// T2. At the trusted append_range boundary the complete source range has
// already passed the ordinary bounds and distinct-descriptor guards. Only
// allocate for a pristine destination. A failed speculative allocation
// commits nothing and falls back to the original per-element pushes.
pub fn grow(var out: String, var m: Module, dst: String, count: String) {
    if m.explain { m.explanation.append("PURO append_range T2 initial geometric capacity\n"); }
    m.declare(String.new("declare ptr @realloc(ptr, i64)"));
    m.declare(String.new("declare i64 @llvm.ctlz.i64(i64, i1 immarg)"));
    // An empty stack-backed vector can bypass scalar spill on its first
    // oversize append. Never pass a leased pointer to realloc. A populated
    // vector or a bounded foreign receiver stays on the checked path.
    let spill = !m.bounded_output && (m.storage.bulk & 16)!=0 && crate.puro_models.stage()>=12;
    if m.bounded_output || ((m.storage.bulk & 16)!=0 && !spill) {
        out.append("  br i1 %bytes.ok, label %bytes.fast, label %bulk.owner\nbulk.owner:\n  %bulk.fixed = icmp slt i64 %bytes.raw, 0\n  br i1 %bulk.fixed, label %bytes.slow, label %bulk.check\nbulk.check:\n");
    } else { out.append("  br i1 %bytes.ok, label %bytes.fast, label %bulk.check\nbulk.check:\n"); }
    out.append_string(fmt2("  %bulk.old = load ptr, ptr ~\n  %bulk.size = add i64 ~, 0\n",dst,count));
    out.append("  %bulk.null = icmp eq ptr %bulk.old, null\n  %bulk.cap = icmp eq i64 %bytes.cap, 0\n  %bulk.empty = icmp eq i64 %bytes.len, 0\n  %bulk.small = icmp ule i64 %bulk.size, 67108864\n");
    if spill {
        out.append("  %bulk.heap = and i1 %bulk.null, %bulk.cap\n  %bulk.stack = icmp eq i64 %bytes.raw, -9223372036854775552\n  %bulk.fresh = or i1 %bulk.heap, %bulk.stack\n");
    } else { out.append("  %bulk.fresh = and i1 %bulk.null, %bulk.cap\n"); }
    out.append("  %bulk.valid = and i1 %bulk.empty, %bulk.small\n  %bulk.take = and i1 %bulk.fresh, %bulk.valid\n  br i1 %bulk.take, label %bulk.allocate, label %bytes.slow\nbulk.allocate:\n");
    // Match the observable initial capacity of four and repeated doubling.
    out.append("  %bulk.tiny = icmp ult i64 %bulk.size, 4\n  %bulk.need = select i1 %bulk.tiny, i64 4, i64 %bulk.size\n  %bulk.prev = sub i64 %bulk.need, 1\n  %bulk.zeros = call i64 @llvm.ctlz.i64(i64 %bulk.prev, i1 false)\n  %bulk.shift = sub i64 64, %bulk.zeros\n  %bulk.amount = shl i64 1, %bulk.shift\n");
    out.append("  %bulk.new = call ptr @realloc(ptr null, i64 %bulk.amount)\n  %bulk.failed = icmp eq ptr %bulk.new, null\n  br i1 %bulk.failed, label %bytes.slow, label %bulk.commit\nbulk.commit:\n");
    out.append_string(fmt1("  store ptr %bulk.new, ptr ~\n  store i64 %bulk.amount, ptr %bytes.capp\n  br label %bytes.fast\n",dst));
}

// T3. Separate accumulators for 16-byte chunks and the scalar remainder.
// The horizontal sum fits in i16 (16 * 255). Unaligned loads are allowed
// only after checking that an entire chunk remains.
fn vector(var out: String, var m: Module, selected: bool) {
    m.declare(String.new("declare i16 @llvm.vector.reduce.add.v16i16(<16 x i16>)"));
    let separate = selected && m.arm64 && crate.semantic.stage()>=7;
    out.append("  %v.limit = and i64 %sum.n, -16\n  %v.any = icmp ne i64 %v.limit, 0\n");
    if separate { out.append("  br i1 %v.any, label %v.body, label %v.tail\n"); }
    else { out.append("  br i1 %v.any, label %v.body, label %v.rest\n"); }
    out.append("v.body:\n  %v.i = phi i64 [0, %sum.init], [%v.next, %v.body]\n  %v.a = phi i64 [0, %sum.init], [%v.sum, %v.body]\n");
    out.append("  %v.ptr = getelementptr i8, ptr %sum.data, i64 %v.i\n  %v.raw = load <16 x i8>, ptr %v.ptr, align 1\n  %v.wide = zext <16 x i8> %v.raw to <16 x i16>\n");
    out.append("  %v.part = call i16 @llvm.vector.reduce.add.v16i16(<16 x i16> %v.wide)\n  %v.ext = zext i16 %v.part to i64\n  %v.sum = add i64 %v.a, %v.ext\n");
    out.append("  %v.next = add i64 %v.i, 16\n  %v.last = icmp eq i64 %v.next, %v.limit\n  br i1 %v.last, label %v.rest, label %v.body\n");
    if selected && m.arm64 && crate.semantic.stage()>=4 {
        if m.explain { m.explanation.append("SEM S3 bounded byte sum with masked suffix\n"); }
        if separate && m.explain { m.explanation.append("SEM S6 byte sum selected=scalar below 16 bytes rejected=masked load outside input\n"); }
        crate.semantic_simd.remainder(out,separate);
        return;
    }
    out.append("v.rest:\n  %v.base = phi i64 [0, %sum.init], [%v.sum, %v.body]\n  %v.full = icmp eq i64 %v.limit, %sum.n\n  br i1 %v.full, label %sum.end, label %v.tail\n");
    out.append("v.tail:\n  %v.j = phi i64 [%v.limit, %v.rest], [%v.inc, %v.tail]\n  %v.c = phi i64 [%v.base, %v.rest], [%v.r, %v.tail]\n");
    out.append("  %v.p = getelementptr i8, ptr %sum.data, i64 %v.j\n  %v.b = load i8, ptr %v.p\n  %v.y = zext i8 %v.b to i64\n  %v.r = add i64 %v.c, %v.y\n");
    out.append("  %v.inc = add i64 %v.j, 1\n  %v.end = icmp eq i64 %v.inc, %sum.n\n  br i1 %v.end, label %sum.end, label %v.tail\nsum.end:\n  %sum.r = phi i64 [%v.base, %v.rest], [%v.r, %v.tail]\n");
}

// T5. Restrict stack storage to a single bounded byte vector in a leaf.
// Private loans end at the observed access. The only growth is an optional
// reservation and a single zero-fill, dominated by a fresh owner.
pub fn scratch(f: Builder, functions: Array<Node>, g: Graph, def: usize,
               sites: Array<crate.puro_graph.Site>, bytes: Array<u8>): usize {
    if f.blocks.len()>512 || sites.len()==0 { return 0; }
    var i: usize = 0;
    while i<f.locals.len() {
        let local = f.locals[i];
        let ty = local.ty;
        if crate.hir.integer(ty)>=12 && !ty.equals(String.new("()")) &&
           !ty.equals(String.new("bool")) && !ty.equals(String.new("$core_vec<u8>")) { return 0; }
        i += 1;
    }
    i = 0;
    var receivers: usize = 0;
    while i<f.blocks.len() {
        let b = f.blocks[i];
        i += 1;
        if b.kind!=7 { continue; }
        if b.op==14 { receivers += 1; }
        else if b.op==8 {
            let name = functions[b.slot].name;
            if method(name)==0 && !crate.ir_text.starts(name,"$core_vec.$init$") && bytes[b.slot]!=5 { return 0; }
        } else if b.op>7 && b.op!=15 { return 0; }
    }
    if receivers!=1 { return 0; }
    var fill = g.n+0;
    var reserve: usize = 0;
    var count: usize = 0;
    var reads: Array<usize> = [];
    i = 0;
    while i<sites.len() {
        let s = sites[i];
        i += 1;
        if s.arg!=0 { return 0; }
        let call = f.blocks[s.call];
        if s.kind==2 || bytes[s.target]==5 {
            if call.args.len()!=2 { return 0; }
            let size = g.literal(f,call.args[1],s.call);
            if size==0 || size>4096 { return 0; }
            if s.kind==2 && reserve==0 { reserve = size; }
            else if s.kind!=2 && fill==g.n { fill = s.call; count = size; }
            else { return 0; }
        } else {
            if s.kind==5 {
                if !g.copied(f,s.call,false) { return 0; }
            } else if s.kind!=3 && s.kind!=4 { return 0; }
            reads.push(s.loan);
        }
    }
    if count==0 || reserve>count || reads.len()==0 ||
       !crate.puro_views.initialized(f,def,fill,reads) { return 0; }
    return count;
}
