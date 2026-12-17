//! Fast paths for verified core.bytes calls. No speculative allocations.
//! Growth, invalid ranges and overlapping roots use the original MIR body.
use super::*;
use crate::puro::BytePlan;
use std::collections::BTreeSet;

pub(super) fn emit(
    out: &mut String,
    declarations: &mut BTreeSet<String>,
    f: &Function,
    plan: BytePlan,
) {
    let a = |i: usize| format!("%a{}", f.parameters[i]);
    let layout = vector::LAYOUT;
    let dst = a(0);
    writeln!(
        out,
        "  %bytes.lenp = getelementptr {layout}, ptr {dst}, i32 0, i32 1
  %bytes.len = load i64, ptr %bytes.lenp"
    )
    .unwrap();
    if plan == BytePlan::Count {
        let index = a(1);
        let byte = a(2);
        // The induction check proves the counter can never exceed len. Keep
        // the load below the guard even when the data pointer is null.
        writeln!(
            out,
            "  %bytes.valid = icmp ult i64 {index}, %bytes.len
  br i1 %bytes.valid, label %bytes.prepare, label %bytes.empty
bytes.empty:
  ret i64 0
bytes.prepare:
  %bytes.base = load ptr, ptr {dst}
  br label %bytes.loop
bytes.loop:
  %bytes.i = phi i64 [ {index}, %bytes.prepare ], [ %bytes.next, %bytes.loop ]
  %bytes.total = phi i64 [ 0, %bytes.prepare ], [ %bytes.sum, %bytes.loop ]
  %bytes.ptr = getelementptr i8, ptr %bytes.base, i64 %bytes.i
  %bytes.item = load i8, ptr %bytes.ptr
  %bytes.equal = icmp eq i8 %bytes.item, {byte}
  %bytes.increment = zext i1 %bytes.equal to i64
  %bytes.sum = add nuw i64 %bytes.total, %bytes.increment
  %bytes.next = add nuw i64 %bytes.i, 1
  %bytes.more = icmp ult i64 %bytes.next, %bytes.len
  br i1 %bytes.more, label %bytes.loop, label %bytes.end
bytes.end:
  ret i64 %bytes.sum"
        )
        .unwrap();
        return;
    }
    if plan == BytePlan::Find {
        // Only form a pointer into initialized bytes. Empty and out-of-range
        // suffixes return len, exactly as the bundled scalar loop does.
        declarations.insert("declare ptr @memchr(ptr, i32, i64)".into());
        declarations.insert("declare void @llvm.assume(i1)".into());
        // Find the first matching memory byte in a native word. Each lane
        // contributes either eight set bits or none, even for 0 and 255.
        let zeros = if cfg!(target_endian = "little") {
            "cttz"
        } else {
            "ctlz"
        };
        declarations.insert(format!("declare i64 @llvm.{zeros}.i64(i64, i1 immarg)"));
        let index = a(1);
        let byte = a(2);
        writeln!(
            out,
            "  %bytes.valid = icmp ult i64 {index}, %bytes.len
  br i1 %bytes.valid, label %bytes.scan, label %bytes.miss
bytes.scan:
  %bytes.base = load ptr, ptr {dst}
  %bytes.at = getelementptr i8, ptr %bytes.base, i64 {index}
  %bytes.remaining = sub i64 %bytes.len, {index}
  %bytes.fits = icmp uge i64 %bytes.remaining, 8
  br i1 %bytes.fits, label %bytes.prefix, label %bytes.tail
bytes.prefix:
  %bytes.chunk = load <8 x i8>, ptr %bytes.at, align 1
  %bytes.one = insertelement <8 x i8> poison, i8 {byte}, i32 0
  %bytes.all = shufflevector <8 x i8> %bytes.one, <8 x i8> poison, <8 x i32> zeroinitializer
  %bytes.matches = icmp eq <8 x i8> %bytes.chunk, %bytes.all
  %bytes.wide = sext <8 x i1> %bytes.matches to <8 x i8>
  %bytes.mask = bitcast <8 x i8> %bytes.wide to i64
  %bytes.any = icmp ne i64 %bytes.mask, 0
  br i1 %bytes.any, label %bytes.fast, label %bytes.tail
bytes.fast:
  %bytes.bits = call i64 @llvm.{zeros}.i64(i64 %bytes.mask, i1 false)
  %bytes.offset = lshr i64 %bytes.bits, 3
  %bytes.result = add nuw i64 {index}, %bytes.offset
  br label %bytes.return
bytes.tail:
  %bytes.needle = zext i8 {byte} to i32
  %bytes.found = call ptr @memchr(ptr %bytes.at, i32 %bytes.needle, i64 %bytes.remaining)
  %bytes.hit = icmp ne ptr %bytes.found, null
  br i1 %bytes.hit, label %bytes.position, label %bytes.miss
bytes.position:
  %bytes.address = ptrtoint ptr %bytes.found to i64
  %bytes.origin = ptrtoint ptr %bytes.base to i64
  %bytes.index = sub i64 %bytes.address, %bytes.origin
  br label %bytes.return
bytes.return:
  %bytes.idx = phi i64 [%bytes.result, %bytes.fast], [%bytes.index, %bytes.position]
  %bytes.lower = icmp uge i64 %bytes.idx, {index}
  %bytes.upper = icmp ult i64 %bytes.idx, %bytes.len
  call void @llvm.assume(i1 %bytes.lower)
  call void @llvm.assume(i1 %bytes.upper)
  ret i64 %bytes.idx
bytes.miss:
  ret i64 %bytes.len"
        )
        .unwrap();
        return;
    }
    if plan == BytePlan::Match {
        declarations.insert("declare i32 @memcmp(ptr, ptr, i64)".into());
        let index = a(1);
        let token = a(2);
        writeln!(
            out,
            "  %bytes.n = extractvalue {{ ptr, i64 }} {token}, 1
  %bytes.start = icmp ule i64 {index}, %bytes.len
  %bytes.remaining = sub i64 %bytes.len, {index}
  %bytes.fits = icmp ule i64 %bytes.n, %bytes.remaining
  %bytes.valid = and i1 %bytes.start, %bytes.fits
  br i1 %bytes.valid, label %bytes.validated, label %bytes.miss
bytes.miss:
  ret i1 false
bytes.validated:
  %bytes.empty = icmp eq i64 %bytes.n, 0
  br i1 %bytes.empty, label %bytes.equal, label %bytes.test
bytes.equal:
  ret i1 true
bytes.test:
  %bytes.base = load ptr, ptr {dst}
  %bytes.at = getelementptr i8, ptr %bytes.base, i64 {index}
  %bytes.text = extractvalue {{ ptr, i64 }} {token}, 0
  %bytes.cmp = call i32 @memcmp(ptr %bytes.at, ptr %bytes.text, i64 %bytes.n)
  %bytes.same = icmp eq i32 %bytes.cmp, 0
  ret i1 %bytes.same"
        )
        .unwrap();
        return;
    }

    let count = match plan {
        BytePlan::Zeros => a(1),
        BytePlan::Text => {
            writeln!(out, "  %bytes.n = extractvalue {{ ptr, i64 }} {}, 1", a(1)).unwrap();
            "%bytes.n".into()
        }
        BytePlan::Append | BytePlan::Copy => {
            let i = if plan == BytePlan::Copy { 2 } else { 1 };
            let (src, start, n) = (a(i), a(i + 1), a(i + 2));
            writeln!(
                out,
                "  %bytes.slp = getelementptr {layout}, ptr {src}, i32 0, i32 1
  %bytes.sl = load i64, ptr %bytes.slp
  %bytes.distinct = icmp ne ptr {dst}, {src}
  %bytes.start = icmp ule i64 {start}, %bytes.sl
  %bytes.remaining = sub i64 %bytes.sl, {start}
  %bytes.fits = icmp ule i64 {n}, %bytes.remaining
  %bytes.bounds = and i1 %bytes.start, %bytes.fits
  %bytes.valid = and i1 %bytes.bounds, %bytes.distinct
  br i1 %bytes.valid, label %bytes.source, label %bytes.slow
bytes.source:
  %bytes.base = load ptr, ptr {src}
  %bytes.from = getelementptr i8, ptr %bytes.base, i64 {start}"
            )
            .unwrap();
            n
        }
        BytePlan::Match | BytePlan::Find | BytePlan::Count => unreachable!(),
    };
    let offset = if plan == BytePlan::Copy {
        let start = a(1);
        writeln!(
            out,
            "  %bytes.inside = icmp ule i64 {start}, %bytes.len
  %bytes.space = sub i64 %bytes.len, {start}
  %bytes.enough = icmp ule i64 {count}, %bytes.space
  %bytes.ok = and i1 %bytes.inside, %bytes.enough"
        )
        .unwrap();
        start
    } else {
        writeln!(
            out,
            "  %bytes.capp = getelementptr {layout}, ptr {dst}, i32 0, i32 2
  %bytes.cap = load i64, ptr %bytes.capp
  %bytes.space = sub i64 %bytes.cap, %bytes.len
  %bytes.ok = icmp ule i64 {count}, %bytes.space"
        )
        .unwrap();
        "%bytes.len".into()
    };
    writeln!(
        out,
        "  br i1 %bytes.ok, label %bytes.fast, label %bytes.slow
bytes.fast:
  %bytes.data = load ptr, ptr {dst}
  %bytes.to = getelementptr i8, ptr %bytes.data, i64 {offset}"
    )
    .unwrap();
    if plan == BytePlan::Zeros {
        declarations.insert("declare void @llvm.memset.p0.i64(ptr, i8, i64, i1 immarg)".into());
        writeln!(
            out,
            "  call void @llvm.memset.p0.i64(ptr %bytes.to, i8 0, i64 {count}, i1 false)"
        )
        .unwrap();
    } else {
        if plan == BytePlan::Text {
            writeln!(
                out,
                "  %bytes.from = extractvalue {{ ptr, i64 }} {}, 0",
                a(1)
            )
            .unwrap();
        }
        declarations
            .insert("declare void @llvm.memmove.p0.p0.i64(ptr, ptr, i64, i1 immarg)".into());
        writeln!(out,"  call void @llvm.memmove.p0.p0.i64(ptr %bytes.to, ptr %bytes.from, i64 {count}, i1 false)").unwrap();
    }
    if plan != BytePlan::Copy {
        writeln!(
            out,
            "  %bytes.new = add i64 %bytes.len, {count}
  store i64 %bytes.new, ptr %bytes.lenp"
        )
        .unwrap();
    }
    out.push_str("  ret i8 0\nbytes.slow:\n");
}

// A selected slice has no ownership token. A failed bound goes through the
// normal append body so the original assertion site and unwind path survive.
pub(super) fn view(
    body: &mut Body<'_>,
    root: usize,
    op: &Operation,
    destination: &mir::Place,
    unwind: usize,
    checks: OverflowChecks,
) -> Result<String, String> {
    let Operation::Call(_, args) = op else {
        return Err("invalid PURO append".into());
    };
    let Operand::Address(source) = &args[1] else {
        return Err("missing PURO backing owner".into());
    };
    let src = body.place(source, unwind)?.1;
    let start = body.operand(&args[2])?.1;
    let count = body.operand(&args[3])?.1;
    let layout = vector::LAYOUT;
    let ptr = body.tmp(format!("getelementptr {layout}, ptr {src}, i32 0, i32 1"));
    let len = body.tmp(format!("load i64, ptr {ptr}"));
    let valid = body.tmp(format!("icmp ule i64 {start}, {len}"));
    let room = body.tmp(format!("sub i64 {len}, {start}"));
    let fits = body.tmp(format!("icmp ule i64 {count}, {room}"));
    let ok = body.tmp(format!("and i1 {valid}, {fits}"));
    writeln!(
        body.out,
        "  br i1 {ok}, label %range.valid{root}, label %range.error{root}\nrange.error{root}:"
    )
    .unwrap();
    body.operation(op, checks, "i8", unwind, destination)?;
    // The scalar precondition always fails on this edge.
    writeln!(body.out, "  unreachable\nrange.valid{root}:").unwrap();
    let data = body.tmp(format!("load ptr, ptr {src}"));
    let from = body.tmp(format!("getelementptr i8, ptr {data}, i64 {start}"));
    let base = body.tmp(format!(
        "insertvalue {layout} zeroinitializer, ptr {from}, 0"
    ));
    let slice = body.tmp(format!("insertvalue {layout} {base}, i64 {count}, 1"));
    let slice = body.tmp(format!("insertvalue {layout} {slice}, i64 {count}, 2"));
    writeln!(body.out, "  store {layout} {slice}, ptr %puro.view{root}").unwrap();
    Ok("0".into())
}
