//! Lower bootstrap vector reuse, bulk copies and bounded reservations.
use super::*;
use crate::puro::regions::p8::Plan;

const MEMCPY: &str = "declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1 immarg)";
const DESC: &str = vector::LAYOUT;

pub(super) fn entry(b: &mut Body<'_>, plan: &Plan) {
    if plan.bulk.is_some() || plan.spare.is_some() {
        b.declarations.insert(MEMCPY.to_owned());
    }
    if plan.spare.is_some() {
        b.declarations.insert("declare void @free(ptr)".to_owned());
        writeln!(
            b.out,
            "  %p8.slot = alloca {DESC}\n  store {DESC} zeroinitializer, ptr %p8.slot"
        )
        .unwrap();
    }
}

pub(super) fn retire(b: &mut Body<'_>, plan: &Plan) {
    if plan.spare.is_some() {
        let ptr = b.tmp("load ptr, ptr %p8.slot".into());
        writeln!(b.out, "  call void @free(ptr {ptr})").unwrap();
    }
}

// Called only at the original stamped normal drop. Keep at most one
// allocation per activation, never elements with a destruction obligation.
pub(super) fn save(b: &mut Body<'_>, id: usize) {
    let old = b.tmp("load ptr, ptr %p8.slot".into());
    let saved = b.tmp(format!("load {DESC}, ptr %l{id}"));
    let data = b.tmp(format!("extractvalue {DESC} {saved}, 0"));
    let cap = b.tmp(format!("extractvalue {DESC} {saved}, 2"));
    let fits = b.tmp(format!("icmp ule i64 {cap}, 4096"));
    let slot = b.tmp(format!(
        "select i1 {fits}, {DESC} {saved}, {DESC} zeroinitializer"
    ));
    let release = b.tmp(format!("select i1 {fits}, ptr null, ptr {data}"));
    writeln!(b.out,"  call void @free(ptr {old})\n  call void @free(ptr {release})\n  store {DESC} {slot}, ptr %p8.slot").unwrap();
}

// The original reserve succeeded, so length times eight fits and the
// initialized prefix and fresh target cannot overlap. Zero skips the copy.
pub(super) fn bulk(b: &mut Body<'_>, root: usize, exit: usize) {
    let param = b.f.parameters[0];
    writeln!(
        b.out,
        "  %p8.from = load {DESC}, ptr %a{param}
  %p8.n = extractvalue {DESC} %p8.from, 1
  %p8.empty = icmp eq i64 %p8.n, 0
  br i1 %p8.empty, label %b{exit}, label %p8.bulk
p8.bulk:
  %p8.src = extractvalue {DESC} %p8.from, 0
  %p8.dst = load ptr, ptr %l{root}
  %p8.bytes = shl i64 %p8.n, 3
  call void @llvm.memcpy.p0.p0.i64(ptr %p8.dst, ptr %p8.src, i64 %p8.bytes, i1 false)
  %p8.size = getelementptr {DESC}, ptr %l{root}, i32 0, i32 1
  store i64 %p8.n, ptr %p8.size
  br label %b{exit}"
    )
    .unwrap();
}

pub(super) fn reuse(b: &mut Body<'_>, op: &Operation, unwind: usize) -> Result<String, String> {
    let Operation::Call(id, args) = op else {
        return Err("invalid P8 copy".into());
    };
    let [Operand::Address(src)] = args.as_slice() else {
        return Err("invalid P8 copy argument".into());
    };
    let ptr = b.place(src, unwind)?.1;
    writeln!(
        b.out,
        "  %p8.input = load {DESC}, ptr {ptr}
  %p8.len = extractvalue {DESC} %p8.input, 1
  %p8.spare = load {DESC}, ptr %p8.slot
  %p8.cap = extractvalue {DESC} %p8.spare, 2
  %p8.same = icmp eq i64 %p8.cap, %p8.len
  %p8.live = icmp ne i64 %p8.len, 0
  %p8.hit = and i1 %p8.same, %p8.live
  store {DESC} zeroinitializer, ptr %p8.slot
  %p8.buffer = extractvalue {DESC} %p8.spare, 0
  br i1 %p8.hit, label %p8.reuse, label %p8.fresh
p8.reuse:
  %p8.source = extractvalue {DESC} %p8.input, 0
  %p8.count = shl i64 %p8.len, 3
  call void @llvm.memcpy.p0.p0.i64(ptr %p8.buffer, ptr %p8.source, i64 %p8.count, i1 false)
  %p8.restored = insertvalue {DESC} %p8.spare, i64 %p8.len, 1
  br label %p8.join
p8.fresh:
  call void @free(ptr %p8.buffer)
  %p8.new = call {DESC} @clust.f{id}(ptr %fault, ptr {ptr})
  %p8.failed = load i1, ptr %fault
  br i1 %p8.failed, label %b{unwind}, label %p8.join
p8.join:
  %p8.result = phi {DESC} [ %p8.restored, %p8.reuse ], [ %p8.new, %p8.fresh ]"
    )
    .unwrap();
    Ok("%p8.result".into())
}

// A successful dynamic hint only seeds the capacity. A failed speculative
// allocation leaves the descriptor empty and falls through to normal push.
// A shorter or longer run is safe. Every append retains the original check.
pub(super) fn hint(b: &mut Body<'_>, op: &Operation, unwind: usize) -> Result<(), String> {
    let Operation::Call(_, args) = op else {
        return Err("invalid P8 push".into());
    };
    let Operand::Address(dst) = &args[0] else {
        return Err("invalid P8 destination".into());
    };
    let ptr = b.place(dst, unwind)?.1;
    b.declarations
        .insert("declare ptr @realloc(ptr, i64)".to_string());
    writeln!(
        b.out,
        "  %p8.capp = getelementptr {DESC}, ptr {ptr}, i32 0, i32 2
  %p8.capacity = load i64, ptr %p8.capp
  %p8.first = icmp eq i64 %p8.capacity, 0
  %p8.offset = sub i64 %p8.bound, 5
  %p8.useful = icmp ult i64 %p8.offset, 4092
  %p8.try = and i1 %p8.first, %p8.useful
  br i1 %p8.try, label %p8.reserve, label %p8.push
p8.reserve:
  %p8.amount = shl i64 %p8.bound, 3
  %p8.block = call ptr @realloc(ptr null, i64 %p8.amount)
  %p8.missing = icmp eq ptr %p8.block, null
  br i1 %p8.missing, label %p8.push, label %p8.commit
p8.commit:
  store ptr %p8.block, ptr {ptr}
  store i64 %p8.bound, ptr %p8.capp
  br label %p8.push
p8.push:"
    )
    .unwrap();
    Ok(())
}
