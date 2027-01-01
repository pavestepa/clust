use crate.ir_format.{fmt1,fmt2,fmt3,fmt4};
// Reserved core operations require both a trusted name and the exact ABI.
// A user loop needs a separate induction proof.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.ir_text.id;
use crate.ir_module.Module;

fn signature(f: Builder, result: str, args: str): bool {
    if !f.result.equals(String.new(result)) || f.parameters.len()!=str_byte_len(args) { return false; }
    var i: usize = 0;
    while i<f.parameters.len() {
        let local = f.locals[f.parameters[i]];
        let access = local.flags & 3;
        let arg = str_byte_at(args,i);
        if arg==114 || arg==119 {
            if !local.ty.equals(String.new("$core_vec<u8>")) || access!=(if arg==114 {1} else {2}) { return false; }
        } else {
            if access!=0 { return false; }
            if arg==98 && !local.ty.equals(String.new("u8")) { return false; }
            if arg==110 && !local.ty.equals(String.new("usize")) { return false; }
            if arg==116 && !local.ty.equals(String.new("str")) { return false; }
        }
        i += 1;
    }
    return true;
}

pub fn select(name: String, f: Builder, functions: Array<Node>, views: Array<bool>): u8 {
    if name.equals(String.new("$core_bytes_match_text")) && signature(f,"bool","rnt") { return 1; }
    if name.equals(String.new("$core_bytes_scan_byte")) && signature(f,"usize","rnb") { return 2; }
    if name.equals(String.new("$core_bytes_push_text")) && signature(f,"()","wt") { return 4; }
    if name.equals(String.new("$core_bytes_append_zeros")) && signature(f,"()","wn") { return 5; }
    if name.equals(String.new("$core_bytes_append_range")) && signature(f,"()","wrnn") { return 6; }
    if name.equals(String.new("$core_bytes_copy_range")) && signature(f,"()","wnrnn") { return 7; }
    if signature(f,"usize","rnb") { return crate.puro_scan.prove(f,functions,views); }
    return 0;
}

fn argument(f: Builder, index: usize): String {
    return id("%a",f.parameters[index]);
}

pub fn emit(var out: String, var m: Module, f: Builder, plan: u8) {
    let dst = argument(f,0);
    let arg1 = argument(f,1);
    out.append_string(fmt1("  %bytes.lenp = getelementptr { ptr, i64, i64 }, ptr ~, i32 0, i32 1\n  %bytes.len = load i64, ptr %bytes.lenp\n",dst));
    if plan==3 {
        let byte = argument(f,2);
        out.append_string(fmt2("  %bytes.valid = icmp ult i64 ~, %bytes.len\n  br i1 %bytes.valid, label %bytes.prepare, label %bytes.empty\nbytes.empty:\n  ret i64 0\nbytes.prepare:\n  %bytes.base = load ptr, ptr ~\n  br label %bytes.loop\n",arg1,dst));
        out.append_string(fmt1("bytes.loop:\n  %bytes.i = phi i64 [ ~, %bytes.prepare ], [ %bytes.next, %bytes.loop ]\n  %bytes.total = phi i64 [ 0, %bytes.prepare ], [ %bytes.sum, %bytes.loop ]\n  %bytes.ptr = getelementptr i8, ptr %bytes.base, i64 %bytes.i\n",arg1));
        out.append_string(fmt1("  %bytes.item = load i8, ptr %bytes.ptr\n  %bytes.equal = icmp eq i8 %bytes.item, ~\n  %bytes.increment = zext i1 %bytes.equal to i64\n  %bytes.sum = add nuw i64 %bytes.total, %bytes.increment\n  %bytes.next = add nuw i64 %bytes.i, 1\n",byte));
        out.append("  %bytes.more = icmp ult i64 %bytes.next, %bytes.len\n  br i1 %bytes.more, label %bytes.loop, label %bytes.end\nbytes.end:\n  ret i64 %bytes.sum\n");
        return;
    }
    if plan==2 {
        m.declare(String.new("declare ptr @memchr(ptr, i32, i64)"));
        m.declare(String.new("declare void @llvm.assume(i1)"));
        m.declare(String.new("declare i64 @llvm.cttz.i64(i64, i1 immarg)"));
        let byte = argument(f,2);
        out.append_string(fmt3("  %bytes.valid = icmp ult i64 ~, %bytes.len\n  br i1 %bytes.valid, label %bytes.scan, label %bytes.miss\nbytes.scan:\n  %bytes.base = load ptr, ptr ~\n  %bytes.at = getelementptr i8, ptr %bytes.base, i64 ~\n",arg1,dst,arg1));
        out.append_string(fmt1("  %bytes.remaining = sub i64 %bytes.len, ~\n  %bytes.fits = icmp uge i64 %bytes.remaining, 8\n  br i1 %bytes.fits, label %bytes.prefix, label %bytes.tail\nbytes.prefix:\n  %bytes.chunk = load <8 x i8>, ptr %bytes.at, align 1\n",arg1));
        out.append_string(fmt1("  %bytes.one = insertelement <8 x i8> poison, i8 ~, i32 0\n  %bytes.all = shufflevector <8 x i8> %bytes.one, <8 x i8> poison, <8 x i32> zeroinitializer\n  %bytes.matches = icmp eq <8 x i8> %bytes.chunk, %bytes.all\n",byte));
        out.append("  %bytes.wide = sext <8 x i1> %bytes.matches to <8 x i8>\n  %bytes.mask = bitcast <8 x i8> %bytes.wide to i64\n  %bytes.any = icmp ne i64 %bytes.mask, 0\n  br i1 %bytes.any, label %bytes.fast, label %bytes.tail\nbytes.fast:\n");
        out.append_string(fmt2("  %bytes.bits = call i64 @llvm.cttz.i64(i64 %bytes.mask, i1 false)\n  %bytes.offset = lshr i64 %bytes.bits, 3\n  %bytes.result = add nuw i64 ~, %bytes.offset\n  br label %bytes.return\nbytes.tail:\n  %bytes.needle = zext i8 ~ to i32\n",arg1,byte));
        out.append("  %bytes.found = call ptr @memchr(ptr %bytes.at, i32 %bytes.needle, i64 %bytes.remaining)\n  %bytes.hit = icmp ne ptr %bytes.found, null\n  br i1 %bytes.hit, label %bytes.position, label %bytes.miss\nbytes.position:\n");
        out.append("  %bytes.address = ptrtoint ptr %bytes.found to i64\n  %bytes.origin = ptrtoint ptr %bytes.base to i64\n  %bytes.index = sub i64 %bytes.address, %bytes.origin\n  br label %bytes.return\nbytes.return:\n  %bytes.idx = phi i64 [%bytes.result, %bytes.fast], [%bytes.index, %bytes.position]\n");
        out.append_string(fmt1("  %bytes.lower = icmp uge i64 %bytes.idx, ~\n  %bytes.upper = icmp ult i64 %bytes.idx, %bytes.len\n  call void @llvm.assume(i1 %bytes.lower)\n  call void @llvm.assume(i1 %bytes.upper)\n  ret i64 %bytes.idx\nbytes.miss:\n",arg1));
        out.append("  ret i64 %bytes.len\n");
        return;
    }
    if plan==1 {
        m.declare(String.new("declare i32 @memcmp(ptr, ptr, i64)"));
        let token = argument(f,2);
        out.append_string(fmt3("  %bytes.n = extractvalue { ptr, i64 } ~, 1\n  %bytes.start = icmp ule i64 ~, %bytes.len\n  %bytes.remaining = sub i64 %bytes.len, ~\n  %bytes.fits = icmp ule i64 %bytes.n, %bytes.remaining\n  %bytes.valid = and i1 %bytes.start, %bytes.fits\n",token,arg1,arg1));
        out.append("  br i1 %bytes.valid, label %bytes.validated, label %bytes.miss\nbytes.miss:\n  ret i1 false\nbytes.validated:\n  %bytes.empty = icmp eq i64 %bytes.n, 0\n  br i1 %bytes.empty, label %bytes.equal, label %bytes.test\nbytes.equal:\n");
        out.append_string(fmt3("  ret i1 true\nbytes.test:\n  %bytes.base = load ptr, ptr ~\n  %bytes.at = getelementptr i8, ptr %bytes.base, i64 ~\n  %bytes.text = extractvalue { ptr, i64 } ~, 0\n  %bytes.cmp = call i32 @memcmp(ptr %bytes.at, ptr %bytes.text, i64 %bytes.n)\n",dst,arg1,token));
        out.append("  %bytes.same = icmp eq i32 %bytes.cmp, 0\n  ret i1 %bytes.same\n");
        return;
    }
    var count = crate.expressions.copy_name(arg1);
    if plan==4 {
        out.append_string(fmt1("  %bytes.n = extractvalue { ptr, i64 } ~, 1\n",arg1));
        count = String.new("%bytes.n");
    } else if plan==6 || plan==7 {
        let i: usize = if plan==7 {2} else {1};
        let src = argument(f,i);
        let start = argument(f,i+1);
        count = argument(f,i+2);
        out.append_string(fmt4("  %bytes.slp = getelementptr { ptr, i64, i64 }, ptr ~, i32 0, i32 1\n  %bytes.sl = load i64, ptr %bytes.slp\n  %bytes.distinct = icmp ne ptr ~, ~\n  %bytes.start = icmp ule i64 ~, %bytes.sl\n",src,dst,src,start));
        out.append_string(fmt2("  %bytes.remaining = sub i64 %bytes.sl, ~\n  %bytes.fits = icmp ule i64 ~, %bytes.remaining\n  %bytes.bounds = and i1 %bytes.start, %bytes.fits\n  %bytes.valid = and i1 %bytes.bounds, %bytes.distinct\n",start,count));
        out.append_string(fmt2("  br i1 %bytes.valid, label %bytes.source, label %bytes.slow\nbytes.source:\n  %bytes.base = load ptr, ptr ~\n  %bytes.from = getelementptr i8, ptr %bytes.base, i64 ~\n",src,start));
    }
    var offset = String.new("%bytes.len");
    if plan==7 {
        let start = arg1;
        out.append_string(fmt3("  %bytes.inside = icmp ule i64 ~, %bytes.len\n  %bytes.space = sub i64 %bytes.len, ~\n  %bytes.enough = icmp ule i64 ~, %bytes.space\n  %bytes.ok = and i1 %bytes.inside, %bytes.enough\n",start,start,count));
        offset = crate.expressions.copy_name(start);
    } else {
        out.append_string(fmt1("  %bytes.capp = getelementptr { ptr, i64, i64 }, ptr ~, i32 0, i32 2\n",dst));
        // Mask only the sinks reached from a proved temporary. An unrelated
        // text operation must not pay for a scoped range append.
        if m.bounded_output || (m.storage.bulk & crate.puro_lifetimes.sink(plan))!=0 {
            out.append("  %bytes.raw = load i64, ptr %bytes.capp\n  %bytes.cap = and i64 %bytes.raw, 9223372036854775807\n");
        } else { out.append("  %bytes.cap = load i64, ptr %bytes.capp\n"); }
        out.append_string(fmt1("  %bytes.space = sub i64 %bytes.cap, %bytes.len\n  %bytes.ok = icmp ule i64 ~, %bytes.space\n",count));
    }
    if plan==6 && (crate.puro_trials.flags() & 2)!=0 {
        crate.puro_trials.grow(out,m,dst,count);
    } else { out.append("  br i1 %bytes.ok, label %bytes.fast, label %bytes.slow\n"); }
    out.append_string(fmt2("bytes.fast:\n  %bytes.data = load ptr, ptr ~\n  %bytes.to = getelementptr i8, ptr %bytes.data, i64 ~\n",dst,offset));
    if plan==5 {
        m.declare(String.new("declare void @llvm.memset.p0.i64(ptr, i8, i64, i1 immarg)"));
        out.append_string(fmt1("  call void @llvm.memset.p0.i64(ptr %bytes.to, i8 0, i64 ~, i1 false)\n",count));
    } else {
        if plan==4 {
            out.append_string(fmt1("  %bytes.from = extractvalue { ptr, i64 } ~, 0\n",arg1));
        }
        m.declare(String.new("declare void @llvm.memmove.p0.p0.i64(ptr, ptr, i64, i1 immarg)"));
        out.append_string(fmt1("  call void @llvm.memmove.p0.p0.i64(ptr %bytes.to, ptr %bytes.from, i64 ~, i1 false)\n",count));
    }
    if plan!=7 {
        out.append_string(fmt1("  %bytes.new = add i64 %bytes.len, ~\n  store i64 %bytes.new, ptr %bytes.lenp\n",count));
    }
    out.append("  ret i8 0\nbytes.slow:\n");
}
