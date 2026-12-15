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
    if plan == BytePlan::Find {
        // Only form a pointer into initialized bytes. Empty and out-of-range
        // suffixes return len, exactly as the bundled scalar loop does.
        declarations.insert("declare ptr @memchr(ptr, i32, i64)".into());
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
  %bytes.needle = zext i8 {byte} to i32
  %bytes.found = call ptr @memchr(ptr %bytes.at, i32 %bytes.needle, i64 %bytes.remaining)
  %bytes.hit = icmp ne ptr %bytes.found, null
  br i1 %bytes.hit, label %bytes.position, label %bytes.miss
bytes.position:
  %bytes.address = ptrtoint ptr %bytes.found to i64
  %bytes.origin = ptrtoint ptr %bytes.base to i64
  %bytes.index = sub i64 %bytes.address, %bytes.origin
  ret i64 %bytes.index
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
        BytePlan::Match | BytePlan::Find => unreachable!(),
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
