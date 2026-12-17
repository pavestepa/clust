//! Activation-owned backing storage. The regular vector owners stay empty.
//! Reallocation of a pointer inside the pool is never allowed.
use super::*;
use crate::puro::regions::Arena;

pub(super) fn entry(b: &mut Body<'_>, pool: &Arena) {
    if pool.members.is_empty() {
        return;
    }
    if pool.stack {
        writeln!(
            b.out,
            "  %puro.pool = alloca [{} x i8], align 16",
            pool.bytes
        )
        .unwrap();
    } else {
        b.declarations
            .insert("declare ptr @realloc(ptr, i64)".into());
        b.declarations.insert("declare void @free(ptr)".into());
        b.out
            .push_str("  %puro.pool = alloca ptr\n  store ptr null, ptr %puro.pool\n");
    }
    for member in pool.members.values() {
        writeln!(
            b.out,
            "  %puro.view{} = alloca {}",
            member.root,
            vector::LAYOUT
        )
        .unwrap();
    }
}

pub(super) fn prepare(b: &mut Body<'_>, pool: &Arena, pc: usize, unwind: usize) {
    let layout = vector::LAYOUT;
    for member in pool.members.values().filter(|s| s.def == pc) {
        writeln!(
            b.out,
            "  store {layout} zeroinitializer, ptr %puro.view{}",
            member.root
        )
        .unwrap();
    }
    let Some(s) = pool.members.get(&pc) else {
        return;
    };
    let root = s.root;
    let old = b.tmp(format!("load ptr, ptr %puro.view{root}"));
    let first = b.tmp(format!("icmp eq ptr {old}, null"));
    writeln!(
        b.out,
        "  br i1 {first}, label %pool_bind{pc}, label %pool_ready{pc}\npool_bind{pc}:"
    )
    .unwrap();
    let base = if pool.stack {
        "%puro.pool".to_owned()
    } else {
        let current = b.tmp("load ptr, ptr %puro.pool".into());
        let missing = b.tmp(format!("icmp eq ptr {current}, null"));
        writeln!(
            b.out,
            "  br i1 {missing}, label %pool_new{pc}, label %pool_active{pc}\npool_new{pc}:"
        )
        .unwrap();
        let pointer = b.tmp(format!("call ptr @realloc(ptr null, i64 {})", pool.bytes));
        let failed = b.tmp(format!("icmp eq ptr {pointer}, null"));
        writeln!(b.out,"  store ptr {pointer}, ptr %puro.pool\n  br i1 {failed}, label %b{unwind}, label %pool_active{pc}\npool_active{pc}:").unwrap();
        b.tmp("load ptr, ptr %puro.pool".into())
    };
    let data = b.tmp(format!("getelementptr i8, ptr {base}, i64 {}", s.offset));
    let descriptor = b.tmp(format!(
        "insertvalue {layout} zeroinitializer, ptr {data}, 0"
    ));
    let ready = b.tmp(format!(
        "insertvalue {layout} {descriptor}, i64 {}, 2",
        s.capacity
    ));
    writeln!(b.out,"  store {layout} {ready}, ptr %puro.view{root}\n  br label %pool_ready{pc}\npool_ready{pc}:").unwrap();
}

pub(super) fn retire(b: &mut Body<'_>, pool: &Arena) {
    if !pool.stack && !pool.members.is_empty() {
        let base = b.tmp("load ptr, ptr %puro.pool".into());
        writeln!(b.out, "  call void @free(ptr {base})").unwrap();
    }
}
