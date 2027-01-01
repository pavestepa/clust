// Count delimited records satisfying an existential literal predicate.
// The three proofs cover the scan, the range wrapper and the outer count.
// A matching signature alone is insufficient for any of the three.
use core.string.String;
use crate.semantic_schedule.Code;
use crate.flow.Builder;
use crate.hir.Node;
use crate.ir_body.Body;
use crate.ir_module.Module;
use crate.ir_text.number;
use crate.ir_format.{fmt2,fmt3};
use crate.puro_graph.direct;
use crate.semantic_match.{Walk,input,value,plain};

fn byte_literal(var w: Walk, f: Builder): usize {
    if !w.take(f,1,1) { return 256; }
    let a = f.blocks[w.last].args[0];
    if a.kind!=3 || !a.ty.equals(String.new("u8")) || a.bits>255 { return 256; }
    return a.bits as usize;
}

fn locate(var w: Walk, f: Builder, m: Module, src: usize, offset: usize): bool {
    let c = w.dst+0;
    if !w.take(f,8,3) { return false; }
    let b = f.blocks[w.last];
    return m.bytes[b.slot]==2 && direct(b.args[0],src) && value(b.args[1],offset) && value(b.args[2],c);
}

fn condition(var w: Walk, f: Builder, functions: Array<Node>, data: usize, i: usize): bool {
    if !w.read(f,i) { return false; }
    let pos = w.dst+0;
    if !w.length(f,functions,data) { return false; }
    let n = w.dst+0;
    return w.binary(f,"<",pos,n) && w.branch(f);
}

fn plus_one(var w: Walk, f: Builder, i: usize): bool {
    if !w.read(f,i) { return false; }
    let a = w.dst+0;
    if !w.literal(f,"usize",1) { return false; }
    let one = w.dst+0;
    return w.binary(f,"+",a,one);
}

fn assign(var w: Walk, f: Builder, dst: usize): bool {
    if !w.next(f,7) { return false; }
    let b = f.blocks[w.last];
    return b.op==1 && plain(b.target,dst) && b.args.len()==1 && value(b.args[0],w.dst);
}

fn predicate(f: Builder, functions: Array<Node>, m: Module, delim: usize, var token: String): bool {
    if !input(f) || f.parameters.len()!=1 || !f.result.equals(String.new("bool")) { return false; }
    var w = Walk.new(f);
    w.closed = true;
    if !w.loan(f,f.parameters[0]) { return false; }
    let data = w.dst+0;
    if !w.loan(f,data) { return false; }
    let src = w.dst+0;
    if !w.literal(f,"usize",0) { return false; }
    let start = w.dst+0;
    let first = byte_literal(w,f);
    if first==256 || !locate(w,f,m,src,start) || !w.bind(f) { return false; }
    let i = w.dst+0;
    if !w.next(f,3) { return false; }
    let head = w.pc+0;
    if !condition(w,f,functions,data,i) { return false; }
    let miss = f.blocks[w.last].other+0;
    if !w.loan(f,data) { return false; }
    let line = w.dst+0;
    if !w.read(f,i) { return false; }
    let offset = w.dst+0;
    if !w.take(f,1,1) { return false; }
    let arg = f.blocks[w.last].args[0];
    if arg.kind!=3 || !arg.ty.equals(String.new("str")) || arg.name.len()==0 ||
       arg.name.len()>64 || arg.name.at(0) as usize!=first { return false; }
    var k: usize = 0;
    while k<arg.name.len() {
        if arg.name.at(k) as usize==delim { return false; }
        k += 1;
    }
    let text = w.dst+0;
    if !w.take(f,8,3) { return false; }
    let call = f.blocks[w.last];
    if m.bytes[call.slot]!=1 || !direct(call.args[0],line) || !value(call.args[1],offset) ||
       !value(call.args[2],text) || !w.branch(f) { return false; }
    let retry = f.blocks[w.last].other+0;
    if !w.literal(f,"bool",1) || !w.finish(f) { return false; }
    w.closed = true;
    w.pc = retry;
    if !w.literal(f,"()",0) || !w.next(f,3) || !w.loan(f,data) { return false; }
    let again = w.dst+0;
    if !plus_one(w,f,i) { return false; }
    let next = w.dst+0;
    if byte_literal(w,f)!=first || !locate(w,f,m,again,next) || !assign(w,f,i) || !w.back(f,head) { return false; }
    w.pc = miss;
    if !w.literal(f,"bool",0) || !w.finish(f) { return false; }
    token.append_string(arg.name);
    return true;
}

fn borrowed(m: Module, id: usize, root: usize, call: usize): bool {
    var i: usize = 0;
    while i<m.regions.len() {
        let r = m.regions[i];
        if r.id==id && r.kind==4 && r.root==root && r.call==call { return true; }
        i += 1;
    }
    return false;
}

fn wrapper(graphs: Array<Builder>, functions: Array<Node>, m: Module, id: usize, delim: usize, var token: String, var via: Array<usize>): bool {
    let f = graphs[id];
    if !input(f) || f.parameters.len()!=3 || !f.result.equals(String.new("bool")) || m.views[id] { return false; }
    var w = Walk.new(f);
    if !w.loan(f,f.parameters[0]) { return false; }
    let data = w.dst+0;
    var params: Array<usize> = [];
    var i: usize = 1;
    while i<3 {
        let p = f.parameters[i];
        if !f.locals[p].ty.equals(String.new("usize")) || (f.locals[p].flags & 3)!=0 || !w.read(f,p) { return false; }
        let v = w.dst+0;
        if !w.copy(f,v) { return false; }
        params.push(w.dst+0);
        i += 1;
    }
    if !w.fresh(f,functions) { return false; }
    let owner = w.dst+0;
    if !w.loan(f,owner) { return false; }
    let dest = w.dst+0;
    if !w.loan(f,data) { return false; }
    let src = w.dst+0;
    if !w.read(f,params[0]) { return false; }
    let start = w.dst+0;
    if !w.read(f,params[1]) { return false; }
    let n = w.dst+0;
    if !w.take(f,8,4) || !borrowed(m,id,owner,w.last) { return false; }
    let append = f.blocks[w.last];
    if m.bytes[append.slot]!=6 || !direct(append.args[0],dest) || !direct(append.args[1],src) ||
       !value(append.args[2],start) || !value(append.args[3],n) || !w.loan(f,owner) { return false; }
    let row = w.dst+0;
    if !w.take(f,8,1) { return false; }
    let call = f.blocks[w.last];
    if !direct(call.args[0],row) || m.views[call.slot] || !w.finish(f) { return false; }
    var target = call.slot+0;
    if crate.semantic.stage()>=11 && (m.logical[call.slot] & 64)!=0 {
        target = crate.semantic_helpers.terminal(graphs,m.views,m.logical,call.slot,64);
        if target>=graphs.len() || (m.logical[target] & 2)==0 { return false; }
        via.push(target);
    }
    return predicate(graphs[target],functions,m,delim,token);
}

pub fn select(var b: Body, var m: Module, graphs: Array<Builder>, functions: Array<Node>,
              var plan: crate.arco.Composition) {
    let f = graphs[b.index];
    select_at(b,m,graphs,functions,f.blocks.len(),plan);
    if plan.closed || crate.semantic.stage()<29 { return; }
    let sites = crate.lira.entries(f,false);
    var k: usize = 0;
    while k<sites.len() && !plan.closed {
        select_at(b,m,graphs,functions,sites[k],plan);
        k += 1;
    }
}

fn select_at(var b: Body, var m: Module, graphs: Array<Builder>, functions: Array<Node>,
             anchor: usize, var plan: crate.arco.Composition) {
    let f = graphs[b.index];
    let no = f.blocks.len();
    var w = Walk.new(f);
    w.closed = true;
    let p = f.parameters[0];
    var data = f.locals.len();
    if anchor<no {
        w.pc = anchor;
        data = crate.lira.receiver(f,anchor);
    } else {
        if !w.loan(f,p) { return; }
        data = w.dst+0;
        if !w.setup(f,false) { return; }
    }
    if data>=f.locals.len() || !w.seed(f,"usize") { return; }
    let i = w.dst+0;
    if !w.seed(f,"u64") { return; }
    let count = w.dst+0;
    if !w.next(f,3) { return; }
    let pre = w.last+0;
    if crate.provenance.contains(plan.starts,pre) { return; }
    let head = w.pc+0;
    if !condition(w,f,functions,data,i) { return; }
    let done = f.blocks[w.last].other+0;
    if !w.loan(f,data) { return; }
    let src = w.dst+0;
    if !w.read(f,i) { return; }
    let offset = w.dst+0;
    let delim = byte_literal(w,f);
    if delim==256 || !locate(w,f,m,src,offset) || !w.bind(f) { return; }
    let end = w.dst+0;
    if !w.loan(f,data) { return; }
    let line = w.dst+0;
    if !w.read(f,i) { return; }
    let start = w.dst+0;
    if !w.read(f,end) { return; }
    let until = w.dst+0;
    if !w.read(f,i) { return; }
    let begin = w.dst+0;
    if !w.binary(f,"-",until,begin) { return; }
    let n = w.dst+0;
    if !w.take(f,8,3) { return; }
    let call = f.blocks[w.last];
    var token = String.new("");
    var via: Array<usize> = [];
    if !direct(call.args[0],line) || !value(call.args[1],start) || !value(call.args[2],n) ||
       !wrapper(graphs,functions,m,call.slot,delim,token,via) || !w.branch(f) { return; }
    let skip = f.blocks[w.last].other+0;
    if !w.increment(f,count,"u64") || !w.literal(f,"()",0) { return; }
    let unit = w.dst+0;
    if !w.next(f,3) { return; }
    let join = w.pc+0;
    w.pc = skip;
    if !w.next(f,7) { return; }
    let alt = f.blocks[w.last];
    if alt.op!=1 || !plain(alt.target,unit) || alt.args.len()!=1 || alt.args[0].kind!=3 ||
       !alt.args[0].ty.equals(String.new("()")) || !w.back(f,join) { return; }
    if !plus_one(w,f,end) || !assign(w,f,i) || !w.back(f,head) { return; }
    w.pc = done;
    let read = w.read(f,count);
    var resume = w.last+0;
    var keep_offset = false;
    var fragment = false;
    if anchor<no {
        var outputs = crate.seal.Outputs.new(i,f.locals.len());
        if !crate.seal.entry(f,anchor,pre,data) ||
           !crate.seal.boundary(f,pre,done,count,f.locals.len(),outputs) { return; }
        keep_offset = outputs.read_first;
        fragment = true;
        resume = done;
    } else if !read || !w.finish(f) {
        if crate.semantic.stage()<28 || !crate.seal.fragment(f,pre,done,count,f.locals.len(),f.locals.len()) { return; }
        fragment = true;
        resume = done;
    }
    if !plan.claim(f,pre,done,fragment,192) { return; }
    if fragment { crate.arco.fragment(m,functions[b.index].name,pre,resume); }
    if anchor<no {
        if keep_offset { crate.arco.entry(m,functions[b.index].name,anchor,"count,offset"); }
        else { crate.arco.entry(m,functions[b.index].name,anchor,"count"); }
    }
    if m.explain {
        if via.len()!=0 {
            m.explanation.append_string(fmt2("SEM U3 ~ verified forwarded predicate ~\n",functions[b.index].name,functions[via[0]].name));
        }
        m.explanation.append_string(fmt3("SEM S2 ~ count matching records delimiter=~ token-bytes=~\n",functions[b.index].name,number(delim),number(token.len())));
    }
    let literal = m.literal(token);
    m.declare(String.new("declare ptr @memchr(ptr, i32, i64)"));
    m.declare(String.new("declare i32 @memcmp(ptr, ptr, i64)"));
    var out = Code.new(pre,plan.starts.len());
    out.three("b~:\n  %^sr.ptr = load ptr, ptr %a~\n  %^sr.lp = getelementptr { ptr, i64, i64 }, ptr %a~, i32 0, i32 1\n",number(pre),number(p),number(p));
    out.three("  %^sr.n = load i64, ptr %^sr.lp\n  %^sr.token = extractvalue { ptr, i64 } ~, 0\n  %^sr.safe = icmp sge i64 %^sr.n, 0\n  br i1 %^sr.safe, label %^sr.scan, label %b~\n^sr.scan:\n  %^sr.i = phi i64 [0, %b~], [%^sr.inc, %^sr.miss], [%^sr.next, %^sr.skip]\n",literal,number(head),number(pre));
    emit(out,pre,delim,token);
    if keep_offset { offset_result(out,i,delim); }
    out.two("  store i64 %^sr.result, ptr %l~\n  br label %b~\n",number(count),number(resume));
    b.out.append_string(out.text);
}

// Search only possible starts. A miss advances one byte, preserving
// overlapping candidates. Only a hit permits skipping to the delimiter.
fn emit(var out: Code, pre: usize, delim: usize, token: String) {
    let n = number(token.len());
    out.two("  %^sr.count = phi i64 [0, %b~], [%^sr.count, %^sr.miss], [%^sr.add, %^sr.skip]\n  %^sr.left = sub i64 %^sr.n, %^sr.i\n  %^sr.fits = icmp uge i64 %^sr.left, ~\n",number(pre),n);
    out.append("  br i1 %^sr.fits, label %^sr.find, label %^sr.exit\n^sr.find:\n  %^sr.p = getelementptr i8, ptr %^sr.ptr, i64 %^sr.i\n");
    out.two("  %^sr.range = sub i64 %^sr.left, ~\n  %^sr.found = call ptr @memchr(ptr %^sr.p, i32 ~, i64 %^sr.range)\n",number(token.len()-1),number(token.at(0) as usize));
    out.append("  %^sr.none = icmp eq ptr %^sr.found, null\n  br i1 %^sr.none, label %^sr.exit, label %^sr.test\n^sr.test:\n");
    out.append("  %^sr.base = ptrtoint ptr %^sr.ptr to i64\n  %^sr.address = ptrtoint ptr %^sr.found to i64\n  %^sr.at = sub i64 %^sr.address, %^sr.base\n");
    out.one("  %^sr.cmp = call i32 @memcmp(ptr %^sr.found, ptr %^sr.token, i64 ~)\n",n);
    out.append("  %^sr.hit = icmp eq i32 %^sr.cmp, 0\n  br i1 %^sr.hit, label %^sr.match, label %^sr.miss\n^sr.miss:\n  %^sr.inc = add i64 %^sr.at, 1\n  br label %^sr.scan\n^sr.match:\n");
    out.one("  %^sr.add = add i64 %^sr.count, 1\n  %^sr.end = add i64 %^sr.at, ~\n",n);
    out.append("  %^sr.rest = sub i64 %^sr.n, %^sr.end\n  %^sr.last = icmp eq i64 %^sr.rest, 0\n  br i1 %^sr.last, label %^sr.exit, label %^sr.seek\n^sr.seek:\n");
    out.one("  %^sr.after = getelementptr i8, ptr %^sr.ptr, i64 %^sr.end\n  %^sr.sep = call ptr @memchr(ptr %^sr.after, i32 ~, i64 %^sr.rest)\n",number(delim));
    out.append("  %^sr.eof = icmp eq ptr %^sr.sep, null\n  br i1 %^sr.eof, label %^sr.exit, label %^sr.skip\n^sr.skip:\n");
    out.append("  %^sr.addr = ptrtoint ptr %^sr.sep to i64\n  %^sr.sep.i = sub i64 %^sr.addr, %^sr.base\n  %^sr.next = add i64 %^sr.sep.i, 1\n  br label %^sr.scan\n^sr.exit:\n");
    out.append("  %^sr.result = phi i64 [%^sr.count, %^sr.scan], [%^sr.count, %^sr.find], [%^sr.add, %^sr.match], [%^sr.add, %^sr.seek]\n");
}

// The source increments the result of scan_byte even on a miss. Empty
// input skips the loop. A final separator gives n, every other final byte
// gives n+1. The signed-length guard ensures this increment fits usize.
fn offset_result(var out: Code, slot: usize, delim: usize) {
    out.append("  %^sr.empty = icmp eq i64 %^sr.n, 0\n  br i1 %^sr.empty, label %^sr.offset, label %^sr.tail\n^sr.tail:\n");
    out.append("  %^sr.prev = sub i64 %^sr.n, 1\n  %^sr.ptr.last = getelementptr i8, ptr %^sr.ptr, i64 %^sr.prev\n");
    out.one("  %^sr.byte = load i8, ptr %^sr.ptr.last, align 1\n  %^sr.open = icmp ne i8 %^sr.byte, ~\n",number(delim));
    out.append("  %^sr.extra = zext i1 %^sr.open to i64\n  %^sr.limit = add nuw i64 %^sr.n, %^sr.extra\n  br label %^sr.offset\n^sr.offset:\n");
    out.one("  %^sr.position = phi i64 [0, %^sr.exit], [%^sr.limit, %^sr.tail]\n  store i64 %^sr.position, ptr %l~\n",number(slot));
}
