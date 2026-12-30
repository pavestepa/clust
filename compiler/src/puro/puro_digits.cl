// M9. Prove the two paths of an unsigned decimal writer. No symbol names
// identify application functions. Track argument origins through scalar
// copies and reborrows, then check the recursive call and final push.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.ir_body.Body;
use crate.ir_module.Module;
use crate.ir_format.fmt1;
use crate.ir_text.id;
use crate.puro_graph.{method,direct};

// 1 = output, 2 = input, 3 = ten, 4 = ASCII zero, 5 = input >= 10,
// 6 = quotient, 7 = remainder, 8 = ASCII code, 9 = byte, 10 = unit.
fn path(f: Builder, functions: Array<Node>, index: usize, large: bool, integer: String): bool {
    var tags: Array<u8> = [];
    while tags.len()<f.locals.len() { tags.push(0); }
    tags[f.parameters[0]] = 1;
    tags[f.parameters[1]] = 2;
    var pc = f.entry+0;
    var fuel = f.blocks.len()+0;
    var branched = false;
    var recursed = false;
    var pushed = false;
    while fuel!=0 {
        fuel -= 1;
        let k = f.blocks[pc];
        pc = k.next;
        if k.kind==5 || k.kind==3 { continue; }
        if k.kind==2 { return branched && pushed && recursed==large; }
        if k.kind==4 {
            if branched || k.target.kind!=1 || tags[k.target.slot]!=5 { return false; }
            branched = true;
            if !large { pc = k.other; }
            continue;
        }
        if k.kind!=7 || k.target.children.len()!=0 || k.args.len()==0 || k.args.len()>2 { return false; }
        let x = k.args[0];
        let t = k.target.slot;
        let ty = f.locals[t].ty;
        var tag: u8 = 0;
        if k.args.len()==1 {
            if k.op==4 && x.kind==2 && direct(x,x.slot) && tags[x.slot]==1 { tag = 1; }
            else if k.op==2 && x.kind==2 && x.children.len()==0 { tag = tags[x.slot]; }
            else if k.op==1 && x.kind==1 { tag = tags[x.slot]; }
            else if k.op==1 && x.kind==3 {
                if x.ty.equals(String.new("()")) { tag = 10; }
                else if x.ty.equals(integer) {
                    if x.bits==10 { tag = 3; }
                    if x.bits==48 { tag = 4; }
                }
            } else if k.op==7 && x.kind==1 && tags[x.slot]==8 && ty.equals(String.new("u8")) { tag = 9; }
        } else {
            let y = k.args[1];
            if y.kind!=1 { return false; }
            let right = tags[y.slot];
            if k.op==6 && x.kind==1 {
                let left = tags[x.slot];
                if left==2 && right==3 {
                    if k.name.equals(String.new(">=")) { tag = 5; }
                    if k.name.equals(String.new("/")) { tag = 6; }
                    if k.name.equals(String.new("%")) { tag = 7; }
                }
                if left==7 && right==4 && k.name.equals(String.new("+")) { tag = 8; }
            } else if k.op==8 && branched && !pushed && x.kind==2 && direct(x,x.slot) && tags[x.slot]==1 {
                if k.slot==index && right==6 && large && !recursed { recursed = true; }
                else if method(functions[k.slot].name)==1 && right==9 && recursed==large { pushed = true; }
                else { return false; }
                tag = 10;
            }
        }
        if tag==0 { return false; }
        if (tag==2 || tag==3 || tag==4 || tag==6 || tag==7 || tag==8) && !ty.equals(integer) { return false; }
        tags[t] = tag;
    }
    return false;
}

pub fn emit(var b: Body, var m: Module, f: Builder, functions: Array<Node>) {
    if f.parameters.len()!=2 || !f.result.equals(String.new("()")) || f.blocks.len()>64 ||
       f.locals.len()>64 || b.resources { return; }
    let out = f.parameters[0];
    let arg = f.parameters[1];
    let integer = f.locals[arg].ty;
    let bits = crate.ir_types.width(integer);
    if !integer.equals(String.new("usize")) {
        if crate.puro_models.stage()<13 || !(integer.equals(String.new("u64")) ||
           integer.equals(String.new("u32")) || integer.equals(String.new("u16")) ||
           integer.equals(String.new("u8"))) { return; }
    }
    if crate.puro_models.stage()>=13 && !crate.puro_models.allowed(m,b.index,32) { return; }
    if !f.locals[out].ty.equals(String.new("$core_vec<u8>")) || (f.locals[out].flags & 3)!=2 ||
       (f.locals[arg].flags & 3)!=0 ||
       !path(f,functions,b.index,false,integer) || !path(f,functions,b.index,true,integer) { return; }
    if m.explain {
        m.explanation.append_string(fmt1("PURO ~ M9 decimal pair writer\n",functions[b.index].name));
    }
    // A signed room check excludes tagged and externally bounded storage.
    // The existing recursive writer handles growth and all remaining inputs.
    m.declare(String.new("@clust.decimal.pairs = private unnamed_addr constant [200 x i8] c\"00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899\", align 2"));
    let dst = id("%a",out);
    var input = id("%a",arg);
    if bits<64 {
        b.out.append_string(crate.ir_format.fmt2("  %digits.extend = zext i~ ~ to i64\n",crate.ir_text.number(bits),input));
        input = String.new("%digits.extend");
    }
    b.out.append_string(fmt1("  %digits.lp = getelementptr {ptr, i64, i64}, ptr ~, i32 0, i32 1\n",dst));
    b.out.append_string(fmt1("  %digits.cp = getelementptr {ptr, i64, i64}, ptr ~, i32 0, i32 2\n",dst));
    b.out.append("  %digits.len = load i64, ptr %digits.lp\n");
    b.out.append("  %digits.cap = load i64, ptr %digits.cp\n");
    b.out.append("  %digits.room = sub i64 %digits.cap, %digits.len\n");
    b.out.append("  %digits.ok = icmp sge i64 %digits.room, 4\n");
    b.out.append_string(fmt1("  %digits.small = icmp ult i64 ~, 10000\n",input));
    b.out.append("  %digits.ready = and i1 %digits.ok, %digits.small\n");
    b.out.append("  br i1 %digits.ready, label %digits.begin, label %digits.slow\n");
    b.out.append("digits.begin:\n");
    b.out.append_string(fmt1("  %digits.ptr = load ptr, ptr ~\n",dst));
    b.out.append("  %digits.dest = getelementptr i8, ptr %digits.ptr, i64 %digits.len\n");
    b.out.append_string(fmt1("  %digits.only = icmp ult i64 ~, 10\n",input));
    b.out.append("  br i1 %digits.only, label %digits.one, label %digits.multi\n");
    b.out.append("digits.one:\n");
    b.out.append_string(fmt1("  %digits.tr = trunc i64 ~ to i8\n",input));
    b.out.append("  %digits.byte = add i8 %digits.tr, 48\n");
    b.out.append("  store i8 %digits.byte, ptr %digits.dest\n");
    b.out.append("  br label %digits.finish\n");
    b.out.append("digits.multi:\n");
    b.out.append_string(fmt1("  %digits.lower = urem i64 ~, 100\n",input));
    b.out.append("  %digits.lo = getelementptr i16, ptr @clust.decimal.pairs, i64 %digits.lower\n");
    b.out.append("  %digits.low = load i16, ptr %digits.lo, align 1\n");
    b.out.append_string(fmt1("  %digits.two = icmp ult i64 ~, 100\n",input));
    b.out.append("  br i1 %digits.two, label %digits.pair, label %digits.long\n");
    b.out.append("digits.long:\n");
    b.out.append_string(fmt1("  %digits.upper = udiv i64 ~, 100\n",input));
    b.out.append_string(fmt1("  %digits.three = icmp ult i64 ~, 1000\n",input));
    b.out.append("  br i1 %digits.three, label %digits.third, label %digits.fourth\n");
    b.out.append("digits.third:\n");
    b.out.append("  %digits.hh = trunc i64 %digits.upper to i8\n");
    b.out.append("  %digits.h = add i8 %digits.hh, 48\n");
    b.out.append("  store i8 %digits.h, ptr %digits.dest\n");
    b.out.append("  br label %digits.pair\n");
    b.out.append("digits.fourth:\n");
    b.out.append("  %digits.hi = getelementptr i16, ptr @clust.decimal.pairs, i64 %digits.upper\n");
    b.out.append("  %digits.high = load i16, ptr %digits.hi, align 1\n");
    b.out.append("  store i16 %digits.high, ptr %digits.dest, align 1\n");
    b.out.append("  br label %digits.pair\n");
    b.out.append("digits.pair:\n");
    b.out.append("  %digits.off = phi i64 [0, %digits.multi], [1, %digits.third], [2, %digits.fourth]\n");
    b.out.append("  %digits.last = getelementptr i8, ptr %digits.dest, i64 %digits.off\n");
    b.out.append("  store i16 %digits.low, ptr %digits.last, align 1\n");
    b.out.append("  %digits.width = add i64 %digits.off, 2\n");
    b.out.append("  br label %digits.finish\n");
    b.out.append("digits.finish:\n");
    b.out.append("  %digits.count = phi i64 [1, %digits.one], [%digits.width, %digits.pair]\n");
    b.out.append("  %digits.total = add i64 %digits.len, %digits.count\n");
    b.out.append("  store i64 %digits.total, ptr %digits.lp\n");
    b.out.append("  ret i8 0\n");
    b.out.append("digits.slow:\n");
}
