// Prove an independent byte recurrence over a fresh copy. A simple
// one-parameter ABI rules out external writers. The input is stable and
// the only use of the final column is a one-based weighted sum.
use core.string.String;
use crate.semantic_schedule.Code;
use crate.flow.Builder;
use crate.hir.Node;
use crate.ir_module.Module;
use crate.ir_body.Body;
use crate.ir_text.number;
use crate.ir_format.{fmt1,fmt2};
use crate.semantic_match.{Walk,value};
use crate.puro_graph.{direct,method};

fn copy_prefix(var w: Walk, f: Builder, functions: Array<Node>, bytes: Array<u8>, x: usize, data: usize, n: usize): bool {
    if !w.loan(f,x) { return false; }
    let dst = w.dst+0;
    if !w.loan(f,data) { return false; }
    let src = w.dst+0;
    if !w.literal(f,"usize",0) { return false; }
    let start = w.dst+0;
    if !w.read(f,n) { return false; }
    let count = w.dst+0;
    if !w.take(f,8,4) { return false; }
    let b = f.blocks[w.last];
    let range = if bytes.len()==0 {functions[b.slot].name.equals(String.new("$core_bytes_append_range"))} else {bytes[b.slot]==6};
    return range && direct(b.args[0],dst) && direct(b.args[1],src) &&
           value(b.args[2],start) && value(b.args[3],count);
}

fn step(var w: Walk, f: Builder, functions: Array<Node>, views: Array<bool>, data: usize, x: usize, n: usize, i: usize): bool {
    if !w.loan(f,x) { return false; }
    let a = w.dst+0;
    if !w.read(f,i) || !w.byte(f,functions,views,a) || !w.cast_to(f,"u32") { return false; }
    let old = w.dst+0;
    if !w.loan(f,data) { return false; }
    let v = w.dst+0;
    if !w.read(f,n) { return false; }
    let offset = w.dst+0;
    if !w.read(f,i) { return false; }
    let index = w.dst+0;
    if !w.binary(f,"+",offset,index) || !w.byte(f,functions,views,v) || !w.cast_to(f,"u32") { return false; }
    let delta = w.dst+0;
    if !w.binary(f,"+",old,delta) || !w.bind(f) { return false; }
    let sum = w.dst+0;
    if !w.loan(f,x) { return false; }
    let dst = w.dst+0;
    if !w.read(f,i) { return false; }
    let pos = w.dst+0;
    if !w.read(f,sum) { return false; }
    let item = w.dst+0;
    if !w.literal(f,"u32",255) { return false; }
    let mask = w.dst+0;
    if !w.binary(f,"&",item,mask) || !w.cast_to(f,"u8") { return false; }
    let byte = w.dst+0;
    if !w.take(f,8,3) { return false; }
    let b = f.blocks[w.last];
    return method(functions[b.slot].name)==4 && direct(b.args[0],dst) &&
           value(b.args[1],pos) && value(b.args[2],byte) && w.increment(f,i,"usize");
}

fn weighted(var w: Walk, f: Builder, functions: Array<Node>, views: Array<bool>, x: usize, j: usize, acc: usize): bool {
    if !w.read(f,acc) { return false; }
    let seed = w.dst+0;
    if !w.read(f,j) { return false; }
    let idx = w.dst+0;
    if !w.literal(f,"usize",1) { return false; }
    let one = w.dst+0;
    if !w.binary(f,"+",idx,one) || !w.cast_to(f,"u64") { return false; }
    let weight = w.dst+0;
    if !w.loan(f,x) { return false; }
    let src = w.dst+0;
    if !w.read(f,j) || !w.byte(f,functions,views,src) || !w.cast_to(f,"u64") { return false; }
    let val = w.dst+0;
    if !w.binary(f,"*",weight,val) { return false; }
    let product = w.dst+0;
    return w.update(f,acc,seed,product) && w.increment(f,j,"usize");
}

pub class Recurrence {
    pub pre: usize;
    pub outer: usize;
    pub n: usize;
    pub x: usize;
    pub ticks: usize;
    pub total: usize;
    pub resume: usize;
    pub fragment: bool;
    pub anchor: usize;
    pub tick_out: usize;
    pub index_out: usize;
    new() {
        self.pre = 0;
        self.outer = 0;
        self.n = 0;
        self.x = 0;
        self.ticks = 0;
        self.total = 0;
        self.resume = 0;
        self.fragment = false;
        self.anchor = 0;
        self.tick_out = 0;
        self.index_out = 0;
    }
}

fn test(var w: Walk, f: Builder, i: usize, n: usize, general: bool): bool {
    if !general { return w.test(f,i,n); }
    if !w.take(f,2,1) { return false; }
    let lhs = f.blocks[w.last].args[0];
    let a = w.dst+0;
    let reversed = crate.semantic_match.plain(lhs,n);
    if !reversed && !crate.semantic_match.plain(lhs,i) { return false; }
    if !w.read(f,if reversed {i} else {n}) { return false; }
    let b = w.dst+0;
    return w.binary(f,if reversed {">"} else {"<"},a,b) && w.branch(f);
}

pub fn recognize(f: Builder, functions: Array<Node>, views: Array<bool>, bytes: Array<u8>,
                 general: bool, var proof: Recurrence): bool {
    if f.parameters.len()!=1 || !crate.semantic_match.input(f) || !f.result.equals(String.new("u64")) { return false; }
    if match_at(f,functions,views,bytes,general,proof,f.blocks.len()) { return true; }
    if crate.semantic.stage()<29 { return false; }
    let sites = crate.lira.entries(f,true);
    var k: usize = 0;
    while k<sites.len() {
        if match_at(f,functions,views,bytes,general,proof,sites[k]) { return true; }
        k += 1;
    }
    return false;
}

fn match_at(f: Builder, functions: Array<Node>, views: Array<bool>, bytes: Array<u8>,
            general: bool, var proof: Recurrence, anchor: usize): bool {
    var w = Walk.new(f);
    var data = f.locals.len();
    if anchor<f.blocks.len() {
        w.pc = anchor;
        data = crate.lira.receiver(f,anchor);
    } else {
        if !w.loan(f,f.parameters[0]) { return false; }
        data = w.dst+0;
        if !w.setup(f,true) { return false; }
    }
    if data>=f.locals.len() || !w.length(f,functions,data) { return false; }
    let len = w.dst+0;
    if !w.literal(f,"usize",2) { return false; }
    let divisor = w.dst+0;
    if !w.binary(f,"/",len,divisor) || !w.bind(f) { return false; }
    let n = w.dst+0;
    if !w.fresh(f,functions) { return false; }
    let x = w.dst+0;
    if !copy_prefix(w,f,functions,bytes,x,data,n) || !w.seed(f,"usize") { return false; }
    let tick = w.dst+0;
    if !w.next(f,3) { return false; }
    let pre = w.last+0;
    let outer = w.pc+0;
    w.closed = true;
    if !w.read(f,tick) { return false; }
    let t = w.dst+0;
    if !w.take(f,1,1) { return false; }
    let literal = f.blocks[w.last].args[0];
    if literal.kind!=3 || !literal.ty.equals(String.new("usize")) || literal.bits>255 { return false; }
    let bound = w.dst+0;
    if !w.binary(f,"<",t,bound) || !w.branch(f) { return false; }
    let finish = f.blocks[w.last].other+0;
    if !w.seed(f,"usize") { return false; }
    let i = w.dst+0;
    if !w.next(f,3) { return false; }
    let inner = w.pc+0;
    if !test(w,f,i,n,general) { return false; }
    let advance = f.blocks[w.last].other+0;
    if general {
        if !crate.semantic_values.iteration(f,functions,views,w.pc,inner,data,x,n,i,f.locals.len()) { return false; }
    } else if !step(w,f,functions,views,data,x,n,i) || !w.back(f,inner) { return false; }
    w.pc = advance;
    if !w.increment(f,tick,"usize") || !w.back(f,outer) { return false; }
    w.pc = finish;
    if !w.seed(f,"usize") { return false; }
    let j = w.dst+0;
    if !w.seed(f,"u64") { return false; }
    let total = w.dst+0;
    if !w.next(f,3) { return false; }
    let fold = w.pc+0;
    if !test(w,f,j,n,general) { return false; }
    let exit = f.blocks[w.last].other+0;
    if general {
        if !crate.semantic_values.iteration(f,functions,views,w.pc,fold,data,x,n,j,total) { return false; }
    } else if !weighted(w,f,functions,views,x,j,total) || !w.back(f,fold) { return false; }
    w.pc = exit;
    let read = w.read(f,total);
    var resume = w.last+0;
    proof.anchor = anchor;
    proof.tick_out = f.locals.len();
    proof.index_out = f.locals.len();
    if anchor<f.blocks.len() {
        var outputs = crate.seal.Outputs.new(tick,j);
        if !crate.seal.entry(f,anchor,pre,data) ||
           !crate.seal.boundary(f,pre,exit,total,x,outputs) { return false; }
        if outputs.read_first { proof.tick_out = tick; }
        if outputs.read_second { proof.index_out = j; }
        proof.fragment = true;
        resume = exit;
    } else if !read || !w.finish(f) {
        if crate.semantic.stage()<28 || !crate.seal.fragment(f,pre,exit,total,f.locals.len(),x) { return false; }
        proof.fragment = true;
        resume = exit;
    }
    proof.pre = pre;
    proof.outer = outer;
    proof.n = n;
    proof.x = x;
    proof.ticks = literal.bits as usize;
    proof.total = total;
    proof.resume = resume;
    return true;
}

// The only redirected block is the outer preheader. All allocation,
// copying and normal and exceptional cleanup still use the original MIR.
pub fn select(var b: Body, var m: Module, f: Builder, functions: Array<Node>,
              var plan: crate.arco.Composition) {
    let no = f.blocks.len();
    var k: usize = 0;
    while k<m.regions.len() {
        if m.regions[k].id==b.index { return; }
        k += 1;
    }
    let general = crate.semantic.stage()>=10 && (m.logical[b.index] & 32)!=0;
    var first = Recurrence.new();
    if match_at(f,functions,m.views,m.bytes,general,first,no) {
        lower(b,m,f,functions,first,general,plan);
    }
    if plan.closed || crate.semantic.stage()<29 { return; }
    let sites = crate.lira.entries(f,true);
    var j: usize = 0;
    while j<sites.len() && !plan.closed {
        var proof = Recurrence.new();
        if match_at(f,functions,m.views,m.bytes,general,proof,sites[j]) {
            lower(b,m,f,functions,proof,general,plan);
        }
        j += 1;
    }
}

fn lower(var b: Body, var m: Module, f: Builder, functions: Array<Node>, proof: Recurrence,
         general: bool, var plan: crate.arco.Composition) {
    if !plan.claim(f,proof.pre,proof.resume,proof.fragment,720) { return; }
    let p = f.parameters[0];
    let pre = proof.pre+0;
    let outer = proof.outer+0;
    let n = proof.n+0;
    let x = proof.x+0;
    let ticks = proof.ticks+0;
    let total = proof.total+0;
    let resume = proof.resume+0;
    if proof.fragment { crate.arco.fragment(m,functions[b.index].name,pre,resume); }
    let keep_tick = proof.tick_out<f.locals.len();
    let keep_index = proof.index_out<f.locals.len();
    if proof.anchor<f.blocks.len() && m.explain {
        if keep_tick && keep_index { crate.arco.entry(m,functions[b.index].name,proof.anchor,"total,tick,index"); }
        else if keep_tick { crate.arco.entry(m,functions[b.index].name,proof.anchor,"total,tick"); }
        else if keep_index { crate.arco.entry(m,functions[b.index].name,proof.anchor,"total,index"); }
        else { crate.arco.entry(m,functions[b.index].name,proof.anchor,"total"); }
    }
    if general && m.explain {
        m.explanation.append_string(fmt1("SEM U2 ~ composed independent updates and weighted observation\n",functions[b.index].name));
    }
    if m.explain {
        m.explanation.append_string(fmt2("SEM S1 ~ independent byte recurrence ticks=~ weighted fold\n",functions[b.index].name,number(ticks)));
    }
    var out = Code.new(pre,plan.starts.len());
    out.three("b~:\n  %^sf.n = load i64, ptr %l~\n  %^sf.ok = icmp ule i64 %^sf.n, 268435456\n  br i1 %^sf.ok, label %^sf.enter, label %b~\n^sf.enter:\n",number(pre),number(n),number(outer));
    out.two("  %^sf.x = load ptr, ptr %l~\n  %^sf.input = load ptr, ptr %a~\n  %^sf.v = getelementptr i8, ptr %^sf.input, i64 %^sf.n\n",number(x),number(p));
    emit(out,m,ticks);
    // The outer bound is a literal. The final fold visits each of n
    // positions once, even when the update count is zero.
    if keep_tick { out.two("  store i64 ~, ptr %l~\n",number(ticks),number(proof.tick_out)); }
    if keep_index { out.one("  store i64 %^sf.n, ptr %l~\n",number(proof.index_out)); }
    out.two("  store i64 %^sf.result, ptr %l~\n  br label %b~\n",number(total),number(resume));
    b.out.append_string(out.text);
}

// For a 16-byte group at i, sum((i+k+1)*y[k]) is i*sum(y)
// plus sum((k+1)*y[k]). Both local sums fit u16 even for all 255s.
// Multiplication and addition of the positions deliberately wrap in i8.
// The preheader bound proves all prefixes fit in u64, including the tail.
fn emit(var out: Code, var m: Module, steps: usize) {
    m.declare(String.new("declare i16 @llvm.vector.reduce.add.v16i16(<16 x i16>)"));
    out.one("  %^sf.factor = insertelement <16 x i8> poison, i8 ~, i32 0\n",number(steps));
    out.append("  %^sf.splat = shufflevector <16 x i8> %^sf.factor, <16 x i8> poison, <16 x i32> zeroinitializer\n");
    let block = crate.arco.weighted(m);
    if block!=0 { crate.semantic_schedule.dot(out,m,block); }
    else {
        out.append("  %^sf.limit = and i64 %^sf.n, -16\n  br label %^sf.test\n^sf.test:\n");
        out.append("  %^sf.i = phi i64 [0, %^sf.enter], [%^sf.next, %^sf.body]\n  %^sf.a = phi i64 [0, %^sf.enter], [%^sf.sum, %^sf.body]\n");
        out.append("  %^sf.full = icmp eq i64 %^sf.i, %^sf.limit\n  br i1 %^sf.full, label %^sf.tail, label %^sf.body\n^sf.body:\n");
        out.append("  %^sf.xp = getelementptr i8, ptr %^sf.x, i64 %^sf.i\n  %^sf.vp = getelementptr i8, ptr %^sf.v, i64 %^sf.i\n");
        out.append("  %^sf.xs = load <16 x i8>, ptr %^sf.xp, align 1\n  %^sf.vs = load <16 x i8>, ptr %^sf.vp, align 1\n");
        out.append("  %^sf.delta = mul <16 x i8> %^sf.vs, %^sf.splat\n  %^sf.y = add <16 x i8> %^sf.xs, %^sf.delta\n  %^sf.wide = zext <16 x i8> %^sf.y to <16 x i16>\n");
        out.append("  %^sf.weighted = mul <16 x i16> %^sf.wide, <i16 1, i16 2, i16 3, i16 4, i16 5, i16 6, i16 7, i16 8, i16 9, i16 10, i16 11, i16 12, i16 13, i16 14, i16 15, i16 16>\n");
        out.append("  %^sf.u = call i16 @llvm.vector.reduce.add.v16i16(<16 x i16> %^sf.wide)\n  %^sf.w = call i16 @llvm.vector.reduce.add.v16i16(<16 x i16> %^sf.weighted)\n");
        out.append("  %^sf.u64 = zext i16 %^sf.u to i64\n  %^sf.w64 = zext i16 %^sf.w to i64\n  %^sf.base = mul i64 %^sf.i, %^sf.u64\n  %^sf.group = add i64 %^sf.base, %^sf.w64\n");
        out.append("  %^sf.sum = add i64 %^sf.a, %^sf.group\n  %^sf.next = add i64 %^sf.i, 16\n  br label %^sf.test\n^sf.tail:\n");
    }
    out.append("  %^sf.j = phi i64 [%^sf.i, %^sf.test], [%^sf.inc, %^sf.one]\n  %^sf.result = phi i64 [%^sf.a, %^sf.test], [%^sf.r, %^sf.one]\n");
    out.append("  %^sf.stop = icmp eq i64 %^sf.j, %^sf.n\n  br i1 %^sf.stop, label %^sf.exit, label %^sf.one\n^sf.one:\n");
    out.append("  %^sf.p = getelementptr i8, ptr %^sf.x, i64 %^sf.j\n  %^sf.q = getelementptr i8, ptr %^sf.v, i64 %^sf.j\n");
    out.append("  %^sf.px = load i8, ptr %^sf.p, align 1\n  %^sf.qv = load i8, ptr %^sf.q, align 1\n");
    out.one("  %^sf.d = mul i8 %^sf.qv, ~\n",number(steps));
    out.append("  %^sf.y1 = add i8 %^sf.px, %^sf.d\n  %^sf.val = zext i8 %^sf.y1 to i64\n  %^sf.inc = add i64 %^sf.j, 1\n");
    out.append("  %^sf.term = mul i64 %^sf.inc, %^sf.val\n  %^sf.r = add i64 %^sf.result, %^sf.term\n  br label %^sf.tail\n^sf.exit:\n");
}
