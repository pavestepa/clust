//! A root frame lives at a stable address while the existing continuation
//! driver invokes its resume entry. The PC is a verified MIR block number.
use super::*;

pub(super) fn header(
    f: &Function,
    id: usize,
    ret: &str,
    root: bool,
    declarations: &mut std::collections::BTreeSet<String>,
    owners: &[(usize, usize)],
    moved: &std::collections::BTreeMap<usize, Vec<Vec<mir::Projection>>>,
) -> Result<String, String> {
    let mut fields = vec!["i32".into(), "i32".into(), "i64".into()];
    for l in &f.locals {
        fields.push(slot_type(l)?);
    }
    fields.extend(owners.iter().map(|_| "i64".to_owned()));
    for (local, _) in owners {
        fields.push(slot_type(&f.locals[*local])?);
    }
    // Moved-part flags follow, one byte array per owner in `moved` order.
    for paths in moved.values() {
        fields.push(format!("[{} x i8]", paths.len()));
    }
    let fields = fields.join(", ");
    declarations.insert(format!("%frame{id} = type {{ {fields} }}"));
    let mut ir = String::new();
    if root {
        writeln!(ir,"define internal {ret} @clust.f{id}(ptr %fault) {{\nentry:\n  %frame = alloca %frame{id}\n  store %frame{id} zeroinitializer, ptr %frame\n  store i32 {}, ptr %frame\n  %result = alloca {ret}\n  store {ret} zeroinitializer, ptr %result\n  call void @clust_runtime_root_v1(ptr %frame, ptr %fault, ptr %result, ptr @clust.resume{id})\n  %value = load {ret}, ptr %result\n  ret {ret} %value\n}}",f.entry).unwrap();
    }
    writeln!(ir,"define internal i32 @clust.resume{id}(ptr %frame, ptr %fault, ptr %result, ptr %delay) {{\nentry:").unwrap();
    Ok(ir)
}

pub(super) fn dispatch(body: &mut Body<'_>, id: usize) {
    writeln!(body.out,"  %error_pc = getelementptr %frame{id}, ptr %frame, i32 0, i32 1\n  %pc = load i32, ptr %frame\n  %failed = load i1, ptr %fault\n  %on_fail = load i32, ptr %error_pc\n  %resume_pc = select i1 %failed, i32 %on_fail, i32 %pc\n  switch i32 %resume_pc, label %bad_pc [").unwrap();
    for n in 0..body.f.blocks.len() {
        writeln!(body.out, "    i32 {n}, label %b{n}").unwrap();
    }
    for (n, block) in body.f.blocks.iter().enumerate() {
        if matches!(
            block.terminator,
            Terminator::Evaluate { .. } | Terminator::CheckPlace { .. }
        ) {
            let error = body.f.blocks.len() + n;
            writeln!(body.out, "    i32 {error}, label %b{error}").unwrap();
        }
    }
    for (n, block) in body.f.blocks.iter().enumerate() {
        if let Terminator::Evaluate {
            operation: Operation::Call(..),
            destination,
            ..
        } = &block.terminator
        {
            if destination.projections.is_empty()
                && body.owners.iter().any(|(id, _)| *id == destination.local)
            {
                let commit = 2 * body.f.blocks.len() + n;
                writeln!(body.out, "    i32 {commit}, label %b{commit}").unwrap();
            }
        }
    }
    body.out.push_str("  ]\nbad_pc:\n  unreachable\n");
}

#[allow(clippy::too_many_arguments)]
pub(super) fn child(
    b: &mut Body<'_>,
    f: &Function,
    id: usize,
    args: &[Operand],
    op: &Operation,
    ptr: &str,
    next: usize,
    unwind: usize,
    owners: &[(usize, usize)],
) -> Result<(), String> {
    let mut values = Vec::new();
    for arg in args {
        values.push(if let Operand::Address(place) = arg {
            ("ptr".into(), b.place(place, unwind)?.1)
        } else {
            b.operand(arg)?
        });
    }
    b.declarations
        .insert("declare ptr @calloc(i64, i64)".into());
    let size = b.tmp(format!(
        "ptrtoint ptr getelementptr (%frame{id}, ptr null, i64 1) to i64"
    ));
    let frame = b.tmp(format!("call ptr @calloc(i64 1, i64 {size})"));
    let failed = b.tmp(format!("icmp eq ptr {frame}, null"));
    writeln!(
        b.out,
        "  br i1 {failed}, label %b{unwind}, label %child{}\nchild{}:\n  store i32 {}, ptr {frame}",
        b.serial, b.serial, f.entry
    )
    .unwrap();
    if matches!(op,Operation::Spawn(..)){
        let Terminator::Evaluate{destination,..}=&b.f.blocks[unwind-b.f.blocks.len()].terminator else{unreachable!()};
        b.initialize(destination.local);
    }
    b.forget_consumed(op);
    let mut clock = 0;
    for ((ty, value), p) in values.into_iter().zip(&f.parameters) {
        let slot = b.tmp(format!(
            "getelementptr %frame{id}, ptr {frame}, i32 0, i32 {}",
            3 + p
        ));
        writeln!(b.out, "  store {ty} {value}, ptr {slot}").unwrap();
        if let Some(index) = owners.iter().position(|(owner, _)| owner == p) {
            clock += 1;
            let stamp = b.tmp(format!(
                "getelementptr %frame{id}, ptr {frame}, i32 0, i32 {}",
                3 + f.locals.len() + index
            ));
            writeln!(b.out, "  store i64 {clock}, ptr {stamp}").unwrap();
        }
    }
    let stamp = b.tmp(format!(
        "getelementptr %frame{id}, ptr {frame}, i32 0, i32 2"
    ));
    writeln!(b.out, "  store i64 {clock}, ptr {stamp}").unwrap();
    for (index, value) in [
        (1, frame),
        (2, format!("@clust.resume{id}")),
        (3, ptr.into()),
    ] {
        let out = b.tmp(format!(
            "getelementptr {{ i64,ptr,ptr,ptr }}, ptr %delay, i32 0, i32 {index}"
        ));
        writeln!(b.out, "  store ptr {value}, ptr {out}").unwrap();
    }
    let status=if matches!(op,Operation::Spawn(..)) {
        let result=llvm_type(&f.result)?;
        writeln!(b.out,"  store i64 ptrtoint (ptr getelementptr ({result}, ptr null, i64 1) to i64), ptr %delay").unwrap();
        4
    }else{3};
    writeln!(
        b.out,
        "  store i32 {next}, ptr %frame\n  store i32 {unwind}, ptr %error_pc\n  ret i32 {status}"
    )
    .unwrap();
    Ok(())
}

pub(super) fn commit_results(b: &mut Body<'_>, id: usize) -> Result<(), String> {
    for (n, block) in b.f.blocks.iter().enumerate() {
        let Terminator::Evaluate {
            operation: Operation::Call(..),
            destination,
            next,
            ..
        } = &block.terminator
        else {
            continue;
        };
        if !destination.projections.is_empty() {
            continue;
        }
        let Some((index, &(local, drop))) = b
            .owners
            .iter()
            .enumerate()
            .find(|(_, (owner, _))| *owner == destination.local)
        else {
            continue;
        };
        let ty = slot_type(&b.f.locals[local])?;
        let commit = 2 * b.f.blocks.len() + n;
        writeln!(b.out, "b{commit}:").unwrap();
        let storage = result_slot(b, id, index);
        let value = b.tmp(format!("load {ty}, ptr {storage}"));
        b.replace_owner(local, drop, &ty, &value, true, b.f.blocks.len() + n);
        writeln!(
            b.out,
            "  store {ty} {value}, ptr %l{local}\n  br label %b{next}"
        )
        .unwrap();
    }
    Ok(())
}

pub(super) fn result_slot(b: &mut Body<'_>, id: usize, index: usize) -> String {
    b.tmp(format!(
        "getelementptr %frame{id}, ptr %frame, i32 0, i32 {}",
        3 + b.f.locals.len() + b.owners.len() + index
    ))
}
