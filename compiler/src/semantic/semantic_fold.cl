// Prove an independent byte recurrence over a fresh copy. A simple
// one-parameter ABI rules out external writers. The input is stable and
// the only use of the final column is a one-based weighted sum.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.ir_module.Module;
use crate.ir_body.Body;
use crate.ir_text.{id,number};
use crate.ir_format.{fmt1,fmt2,fmt3};
use crate.semantic_match.{Walk,value};
use crate.puro_graph.{direct,method};

fn copy_prefix(var w: Walk, f: Builder, m: Module, x: usize, data: usize, n: usize): bool {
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
    return m.bytes[b.slot]==6 && direct(b.args[0],dst) && direct(b.args[1],src) &&
           value(b.args[2],start) && value(b.args[3],count);
}

fn step(var w: Walk, f: Builder, functions: Array<Node>, m: Module, data: usize, x: usize, n: usize, i: usize): bool {
    if !w.loan(f,x) { return false; }
    let a = w.dst+0;
    if !w.read(f,i) || !w.byte(f,functions,m.views,a) || !w.cast_to(f,"u32") { return false; }
    let old = w.dst+0;
    if !w.loan(f,data) { return false; }
    let v = w.dst+0;
    if !w.read(f,n) { return false; }
    let offset = w.dst+0;
    if !w.read(f,i) { return false; }
    let index = w.dst+0;
    if !w.binary(f,"+",offset,index) || !w.byte(f,functions,m.views,v) || !w.cast_to(f,"u32") { return false; }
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

fn weighted(var w: Walk, f: Builder, functions: Array<Node>, m: Module, x: usize, j: usize, acc: usize): bool {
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
    if !w.read(f,j) || !w.byte(f,functions,m.views,src) || !w.cast_to(f,"u64") { return false; }
    let val = w.dst+0;
    if !w.binary(f,"*",weight,val) { return false; }
    let product = w.dst+0;
    return w.update(f,acc,seed,product) && w.increment(f,j,"usize");
}

// The only redirected block is the outer preheader. All allocation,
// copying and normal and exceptional cleanup still use the original MIR.
pub fn select(var b: Body, var m: Module, f: Builder, functions: Array<Node>): usize {
    let no = f.blocks.len();
    var k: usize = 0;
    while k<m.regions.len() {
        if m.regions[k].id==b.index { return no; }
        k += 1;
    }
    var w = Walk.new(f);
    let p = f.parameters[0];
    if !w.loan(f,p) { return no; }
    let data = w.dst+0;
    if !w.length(f,functions,data) { return no; }
    let len = w.dst+0;
    if !w.literal(f,"usize",2) { return no; }
    let divisor = w.dst+0;
    if !w.binary(f,"/",len,divisor) || !w.bind(f) { return no; }
    let n = w.dst+0;
    if !w.fresh(f,functions) { return no; }
    let x = w.dst+0;
    if !copy_prefix(w,f,m,x,data,n) || !w.seed(f,"usize") { return no; }
    let tick = w.dst+0;
    if !w.next(f,3) { return no; }
    let pre = w.last+0;
    let outer = w.pc+0;
    w.closed = true;
    if !w.read(f,tick) { return no; }
    let t = w.dst+0;
    if !w.take(f,1,1) { return no; }
    let literal = f.blocks[w.last].args[0];
    if literal.kind!=3 || !literal.ty.equals(String.new("usize")) || literal.bits>255 { return no; }
    let bound = w.dst+0;
    if !w.binary(f,"<",t,bound) || !w.branch(f) { return no; }
    let finish = f.blocks[w.last].other+0;
    if !w.seed(f,"usize") { return no; }
    let i = w.dst+0;
    if !w.next(f,3) { return no; }
    let inner = w.pc+0;
    if !w.test(f,i,n) { return no; }
    let advance = f.blocks[w.last].other+0;
    if !step(w,f,functions,m,data,x,n,i) || !w.back(f,inner) { return no; }
    w.pc = advance;
    if !w.increment(f,tick,"usize") || !w.back(f,outer) { return no; }
    w.pc = finish;
    if !w.seed(f,"usize") { return no; }
    let j = w.dst+0;
    if !w.seed(f,"u64") { return no; }
    let total = w.dst+0;
    if !w.next(f,3) { return no; }
    let fold = w.pc+0;
    if !w.test(f,j,n) { return no; }
    let exit = f.blocks[w.last].other+0;
    if !weighted(w,f,functions,m,x,j,total) || !w.back(f,fold) { return no; }
    w.pc = exit;
    if !w.read(f,total) { return no; }
    let resume = w.last+0;
    if !w.finish(f) { return no; }
    let ticks = literal.bits as usize;
    if m.explain {
        m.explanation.append_string(fmt2("SEM S1 ~ independent byte recurrence ticks=~ weighted fold\n",functions[b.index].name,number(ticks)));
    }
    b.out.append_string(fmt3("b~:\n  %sf.n = load i64, ptr %l~\n  %sf.ok = icmp ule i64 %sf.n, 268435456\n  br i1 %sf.ok, label %sf.enter, label %b~\nsf.enter:\n",number(pre),number(n),number(outer)));
    b.out.append_string(fmt2("  %sf.x = load ptr, ptr %l~\n  %sf.input = load ptr, ptr %a~\n  %sf.v = getelementptr i8, ptr %sf.input, i64 %sf.n\n",number(x),number(p)));
    emit(b.out,m,ticks);
    b.out.append_string(fmt2("  store i64 %sf.result, ptr %l~\n  br label %b~\n",number(total),number(resume)));
    return pre;
}

// For a 16-byte group at i, sum((i+k+1)*y[k]) is i*sum(y)
// plus sum((k+1)*y[k]). Both local sums fit u16 even for all 255s.
// Multiplication and addition of the positions deliberately wrap in i8.
// The preheader bound proves all prefixes fit in u64, including the tail.
fn emit(var out: String, var m: Module, steps: usize) {
    m.declare(String.new("declare i16 @llvm.vector.reduce.add.v16i16(<16 x i16>)"));
    out.append_string(fmt1("  %sf.factor = insertelement <16 x i8> poison, i8 ~, i32 0\n",number(steps)));
    out.append("  %sf.splat = shufflevector <16 x i8> %sf.factor, <16 x i8> poison, <16 x i32> zeroinitializer\n");
    let block = crate.semantic_schedule.select(m);
    if block!=0 { crate.semantic_schedule.dot(out,m,block); }
    else {
        out.append("  %sf.limit = and i64 %sf.n, -16\n  br label %sf.test\nsf.test:\n");
        out.append("  %sf.i = phi i64 [0, %sf.enter], [%sf.next, %sf.body]\n  %sf.a = phi i64 [0, %sf.enter], [%sf.sum, %sf.body]\n");
        out.append("  %sf.full = icmp eq i64 %sf.i, %sf.limit\n  br i1 %sf.full, label %sf.tail, label %sf.body\nsf.body:\n");
        out.append("  %sf.xp = getelementptr i8, ptr %sf.x, i64 %sf.i\n  %sf.vp = getelementptr i8, ptr %sf.v, i64 %sf.i\n");
        out.append("  %sf.xs = load <16 x i8>, ptr %sf.xp, align 1\n  %sf.vs = load <16 x i8>, ptr %sf.vp, align 1\n");
        out.append("  %sf.delta = mul <16 x i8> %sf.vs, %sf.splat\n  %sf.y = add <16 x i8> %sf.xs, %sf.delta\n  %sf.wide = zext <16 x i8> %sf.y to <16 x i16>\n");
        out.append("  %sf.weighted = mul <16 x i16> %sf.wide, <i16 1, i16 2, i16 3, i16 4, i16 5, i16 6, i16 7, i16 8, i16 9, i16 10, i16 11, i16 12, i16 13, i16 14, i16 15, i16 16>\n");
        out.append("  %sf.u = call i16 @llvm.vector.reduce.add.v16i16(<16 x i16> %sf.wide)\n  %sf.w = call i16 @llvm.vector.reduce.add.v16i16(<16 x i16> %sf.weighted)\n");
        out.append("  %sf.u64 = zext i16 %sf.u to i64\n  %sf.w64 = zext i16 %sf.w to i64\n  %sf.base = mul i64 %sf.i, %sf.u64\n  %sf.group = add i64 %sf.base, %sf.w64\n");
        out.append("  %sf.sum = add i64 %sf.a, %sf.group\n  %sf.next = add i64 %sf.i, 16\n  br label %sf.test\nsf.tail:\n");
    }
    out.append("  %sf.j = phi i64 [%sf.i, %sf.test], [%sf.inc, %sf.one]\n  %sf.result = phi i64 [%sf.a, %sf.test], [%sf.r, %sf.one]\n");
    out.append("  %sf.stop = icmp eq i64 %sf.j, %sf.n\n  br i1 %sf.stop, label %sf.exit, label %sf.one\nsf.one:\n");
    out.append("  %sf.p = getelementptr i8, ptr %sf.x, i64 %sf.j\n  %sf.q = getelementptr i8, ptr %sf.v, i64 %sf.j\n");
    out.append("  %sf.px = load i8, ptr %sf.p, align 1\n  %sf.qv = load i8, ptr %sf.q, align 1\n");
    out.append_string(fmt1("  %sf.d = mul i8 %sf.qv, ~\n",number(steps)));
    out.append("  %sf.y1 = add i8 %sf.px, %sf.d\n  %sf.val = zext i8 %sf.y1 to i64\n  %sf.inc = add i64 %sf.j, 1\n");
    out.append("  %sf.term = mul i64 %sf.inc, %sf.val\n  %sf.r = add i64 %sf.result, %sf.term\n  br label %sf.tail\nsf.exit:\n");
}
