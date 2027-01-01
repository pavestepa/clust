//! A root frame lives at a stable address while the existing continuation
//! driver invokes its resume entry. The PC is a verified MIR block number.
use super::*;

#[allow(clippy::too_many_arguments)]
pub(super) fn header(
    f: &Function,
    id: usize,
    ret: &str,
    root: bool,
    runtime_entry: &str,
    child_words: usize,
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
    let child_field = fields.len();
    if child_words != 0 {
        fields.push(format!("[{child_words} x i64]"));
    }
    let fields = fields.join(", ");
    declarations.insert(format!("%frame{id} = type {{ {fields} }}"));
    let mut ir = String::new();
    if root {
        writeln!(ir,"define internal {ret} @clust.f{id}(ptr %fault) {{\nentry:\n  %frame = alloca %frame{id}\n  store %frame{id} zeroinitializer, ptr %frame\n  store i32 {}, ptr %frame\n  %result = alloca {ret}\n  store {ret} zeroinitializer, ptr %result\n  call void @{runtime_entry}(ptr %frame, ptr %fault, ptr %result, ptr @clust.resume{id})\n  %value = load {ret}, ptr %result\n  ret {ret} %value\n}}",f.entry).unwrap();
    }
    writeln!(ir,"define internal i32 @clust.resume{id}(ptr %frame, ptr %fault, ptr %result, ptr %delay) {{\nentry:").unwrap();
    if child_words != 0 {
        writeln!(
            ir,
            "  %child.slot = getelementptr %frame{id}, ptr %frame, i32 0, i32 {child_field}"
        )
        .unwrap();
    }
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
    spawned: Option<usize>,
    embedded: bool,
) -> Result<(), String> {
    let mut values = Vec::new();
    for arg in args {
        values.push(if let Operand::Address(place) = arg {
            ("ptr".into(), b.place(place, unwind)?.1)
        } else {
            b.operand(arg)?
        });
    }
    let frame = if embedded {
        debug_assert!(spawned.is_none() && owners.is_empty());
        writeln!(
            b.out,
            "  store %frame{id} zeroinitializer, ptr %child.slot\n  store i32 {}, ptr %child.slot",
            f.entry
        )
        .unwrap();
        "%child.slot".to_owned()
    } else {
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
        frame
    };
    if let Some(local) = spawned {
        b.initialize(local);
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
    let status = if matches!(op, Operation::Spawn(..)) {
        let result = llvm_type(&f.result)?;
        writeln!(b.out,"  store i64 ptrtoint (ptr getelementptr ({result}, ptr null, i64 1) to i64), ptr %delay").unwrap();
        4
    } else if embedded {
        8
    } else {
        3
    };
    writeln!(
        b.out,
        "  store i32 {next}, ptr %frame\n  store i32 {unwind}, ptr %error_pc\n  ret i32 {status}"
    )
    .unwrap();
    Ok(())
}

// The task owner stamp follows each move. Only an unconsumed published
// handle has a nonzero stamp on the failure path. Drain it before any
// destructor can invalidate the addresses held by the child. Resuming at
// the same cleanup block after consuming that stamp is idempotent.
pub(super) fn drain_linked(b: &mut Body<'_>, pc: usize) {
    for local in mir::suspension::linked_handle_slots(b.f) {
        let stamp = b.tmp(format!("load i64, ptr %stamp{local}"));
        let live = b.tmp(format!("icmp ne i64 {stamp}, 0"));
        let n = b.serial;
        writeln!(
            b.out,
            "  br i1 {live}, label %drain{n}, label %drained{n}\ndrain{n}:"
        )
        .unwrap();
        let handle = b.tmp(format!("load ptr, ptr %l{local}"));
        let request = b.tmp("getelementptr { i64,ptr,ptr,ptr }, ptr %delay, i32 0, i32 1".into());
        writeln!(b.out,"  store i64 0, ptr %stamp{local}\n  store ptr {handle}, ptr {request}\n  store i1 true, ptr %fault\n  store i32 {pc}, ptr %frame\n  store i32 {pc}, ptr %error_pc\n  ret i32 6\ndrained{n}:").unwrap();
    }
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

/// Transfer only a standalone packet of scalar values. Field zero holds the
/// result (including copy-out values), so the owner can commit it atomically
/// with respect to the suspended caller.
pub(super) fn worker(
    b: &mut Body<'_>,
    id: usize,
    args: &[Operand],
    ptr: &str,
    next: usize,
    unwind: usize,
) -> Result<bool, String> {
    let f = &b.functions[id];
    if !effects::numeric(&f.result)
        || f.parameters
            .iter()
            .any(|&p| !effects::numeric(&f.locals[p].ty))
        || f.parameters
            .iter()
            .any(|&p| parameter_by_reference(&f.locals[p]).is_some())
        || args.iter().any(|arg| matches!(arg, Operand::Address(_)))
    {
        return Ok(false);
    }
    let ret = llvm_type(&f.result)?;
    let values = args
        .iter()
        .map(|arg| b.operand(arg))
        .collect::<Result<Vec<_>, _>>()?;
    let mut fields = vec![ret.clone()];
    fields.extend(values.iter().map(|(ty, _)| ty.clone()));
    let site_index = fields.len();
    fields.push("ptr".into());
    let layout = format!("{{ {} }}", fields.join(", "));
    b.declarations
        .insert("declare ptr @clust_worker_packet_v1(i64)".into());
    let packet = b.tmp(format!("call ptr @clust_worker_packet_v1(i64 ptrtoint (ptr getelementptr ({layout}, ptr null, i64 1) to i64))"));
    let failed = b.tmp(format!("icmp eq ptr {packet}, null"));
    writeln!(
        b.out,
        "  br i1 {failed}, label %b{unwind}, label %work{}\nwork{}:",
        b.serial, b.serial
    )
    .unwrap();
    // On failure the owner calls this entry with a null fault pointer to
    // restore the original static diagnostic site on its own thread.
    let mut thunk = format!(
        "define internal i32 @clust.work{id}(ptr %packet, ptr %fault, ptr %unused, ptr %request) {{
entry:
  %site_slot = getelementptr {layout}, ptr %packet, i32 0, i32 {site_index}
  %restore = icmp eq ptr %fault, null
  br i1 %restore, label %report, label %run
report:
  %origin = load ptr, ptr %site_slot
  call void @clust.fault(ptr %origin)
  ret i32 0
run:
"
    );
    let mut params = vec!["ptr %fault".to_owned()];
    for (i, (ty, value)) in values.iter().enumerate() {
        let field = i + 1;
        let slot = b.tmp(format!(
            "getelementptr {layout}, ptr {packet}, i32 0, i32 {field}"
        ));
        writeln!(b.out, "  store {ty} {value}, ptr {slot}").unwrap();
        writeln!(thunk,"  %p{i} = getelementptr {layout}, ptr %packet, i32 0, i32 {field}\n  %a{i} = load {ty}, ptr %p{i}").unwrap();
        params.push(format!("{ty} %a{i}"));
    }
    writeln!(thunk,"  %r = call {ret} @clust.f{id}({})\n  store {ret} %r, ptr %packet\n  %site = load ptr, ptr @clust.fault_site\n  store ptr %site, ptr %site_slot\n  store ptr null, ptr @clust.fault_site\n  ret i32 0\n}}",params.join(", ")).unwrap();
    b.declarations.insert(thunk);
    for (index, value) in [
        (1, packet),
        (2, format!("@clust.work{id}")),
        (3, ptr.to_owned()),
    ] {
        let field = b.tmp(format!(
            "getelementptr {{ i64,ptr,ptr,ptr }}, ptr %delay, i32 0, i32 {index}"
        ));
        writeln!(b.out, "  store ptr {value}, ptr {field}").unwrap();
    }
    writeln!(b.out,"  store i64 ptrtoint (ptr getelementptr ({ret}, ptr null, i64 1) to i64), ptr %delay\n  store i32 {next}, ptr %frame\n  store i32 {unwind}, ptr %error_pc\n  ret i32 7").unwrap();
    Ok(true)
}
