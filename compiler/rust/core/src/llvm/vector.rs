//! Contiguous native storage for plain and owning elements. The COLI contract
//! for at/__index_write keeps an element view inside its allocation's lifetime.
use super::*;

pub(super) const LAYOUT: &str = "{ ptr, i64, i64 }";

pub(super) fn is_vector(ty: &Type) -> bool {
    matches!(ty,Type::Class{name,..} if name.starts_with("$core_vec<"))
}

// Only operations that depend on the physical vector layout need a
// native body. Higher-level methods follow ordinary Clust call lowering.
pub(super) fn native_method(name: &str) -> bool {
    name.strip_prefix("$core_vec.").is_some_and(|suffix| {
        matches!(
            suffix.split("$g").next().unwrap(),
            "$init"
                | "$drop"
                | "len"
                | "capacity"
                | "clear"
                | "at"
                | "__index_write"
                | "set"
                | "pop"
                | "push"
                | "reserve"
                | "swap"
        )
    })
}

pub(super) fn element_type(f: &Function) -> Option<&Type> {
    f.vector_element(*f.parameters.first()?)
}

pub(super) fn suffix(mask: usize) -> String {
    if mask == 0 {
        ".sized".to_owned()
    } else if mask.is_power_of_two() {
        format!(".column{}", mask.trailing_zeros())
    } else {
        format!(".subset{mask:x}")
    }
}

fn indices(path: &[usize]) -> String {
    path.iter()
        .map(usize::to_string)
        .collect::<Vec<_>>()
        .join(", ")
}

// Construct an ABI-compatible value for the duration of a proven scoped
// access. The at call has already performed its original bounds check.
pub(super) fn restore(
    b: &mut Body<'_>,
    slot: usize,
    base: String,
    mask: usize,
    reads: usize,
) -> Result<String, String> {
    let logical = &b.f.locals[slot].ty;
    let ty = llvm_type(logical)?;
    let fields = crate::puro::regions::leaves(logical, &b.f.classes).ok_or("invalid PURO row")?;
    let mut value = "zeroinitializer".to_string();
    let mut offset = 0;
    for (i, leaf) in fields.iter().enumerate() {
        if mask >> i & 1 == 0 {
            continue;
        }
        if reads >> i & 1 != 0 {
            let at = b.tmp(format!("getelementptr i8, ptr {base}, i64 {offset}"));
            let scalar = llvm_type(&Type::Integer(leaf.ty))?;
            let item = b.tmp(format!("load {scalar}, ptr {at}, align 1"));
            value = b.tmp(format!(
                "insertvalue {ty} {value}, {scalar} {item}, {}",
                indices(&leaf.path)
            ));
        }
        offset += leaf.bytes();
    }
    writeln!(b.out, "  store {ty} {value}, ptr %puro.row{slot}").unwrap();
    Ok(format!("%puro.row{slot}"))
}

pub(super) fn scatter(
    b: &mut Body<'_>,
    update: crate::puro::regions::WriteBack,
) -> Result<(), String> {
    let slot = update.slot;
    let logical = &b.f.locals[slot].ty;
    let ty = llvm_type(logical)?;
    let fields =
        crate::puro::regions::leaves(logical, &b.f.classes).ok_or("invalid PURO update")?;
    let row = b.tmp(format!("load {ty}, ptr %puro.row{slot}"));
    let base = b.tmp(format!("load ptr, ptr %puro.base{slot}"));
    let mut offset = 0;
    for (i, leaf) in fields.iter().enumerate() {
        if update.mask >> i & 1 == 0 {
            continue;
        }
        if update.written >> i & 1 != 0 {
            let at = b.tmp(format!("getelementptr i8, ptr {base}, i64 {offset}"));
            let scalar = llvm_type(&Type::Integer(leaf.ty))?;
            let value = b.tmp(format!("extractvalue {ty} {row}, {}", indices(&leaf.path)));
            writeln!(b.out, "  store {scalar} {value}, ptr {at}, align 1").unwrap();
        }
        offset += leaf.bytes();
    }
    Ok(())
}

/// Only the initialized prefix belongs to the vector. Retire it before
/// cleanup, then destroy slots in index order even if one of them panics.
fn destroy_prefix(out: &mut String, element: &str, drop: usize) {
    writeln!(
        out,
        "  %count = load i64, ptr %lenp
  store i64 0, ptr %lenp
  %empty = icmp eq i64 %count, 0
  br i1 %empty, label %done, label %destroy
destroy:
  %index = phi i64 [ 0, %entry ], [ %next, %destroy ]
  %slot = getelementptr {element}, ptr %data, i64 %index
  call i8 @clust.f{drop}(ptr %fault, ptr %slot)
  %next = add nuw i64 %index, 1
  %more = icmp ult i64 %next, %count
  br i1 %more, label %destroy, label %done
done:"
    )
    .unwrap();
}

// The caller has transferred this argument before calling push or set.
// On failure the vector still owns its old prefix and we own the argument.
fn discard(out: &mut String, element: &str, input: &str, drop: usize) {
    writeln!(
        out,
        "  %discard = alloca {element}
  store {element} {input}, ptr %discard
  call i8 @clust.f{drop}(ptr %fault, ptr %discard)"
    )
    .unwrap();
}

pub(super) fn method(
    element: &Type,
    f: &Function,
    id: usize,
    column: Option<usize>,
    drop: Option<usize>,
    declarations: &mut std::collections::BTreeSet<String>,
) -> Result<String, String> {
    if zero_sized_field(element) {
        return Err("zero-sized Vec needs capacity-only storage".into());
    }
    if drop.is_some() && column.is_some_and(|mask| mask != 0) {
        return Err("packed vector elements cannot own resources".into());
    }
    let logical = element;
    let mut element = llvm_type(element)?;
    let method = f
        .name
        .trim_start_matches("$core_vec.")
        .split("$g")
        .next()
        .unwrap();
    if drop.is_some() {
        match method {
            "at" | "__index_write" if f.result_view.is_none() => {
                return Err("owned vector elements require a borrowed read".into())
            }
            "push" | "set" if f.locals[*f.parameters.last().unwrap()].view.is_some() => {
                return Err("owned vector elements require transfer on insertion".into())
            }
            _ => {}
        }
    }
    // Direct calls pass large plain values by address, including the
    // element arguments of push and set. Load before any possible growth.
    let mut loads = String::new();
    let mut args = f
        .parameters
        .iter()
        .enumerate()
        .map(|(i, p)| {
            let local = &f.locals[*p];
            let ty = slot_type(local)?;
            if parameter_by_reference(local).is_some() {
                writeln!(loads, "  %a{i} = load {ty}, ptr %arg{i}").unwrap();
                Ok(format!("ptr %arg{i}"))
            } else {
                Ok(format!("{ty} %a{i}"))
            }
        })
        .collect::<Result<Vec<_>, String>>()?;
    let result = if f.result_view.is_some() {
        "ptr".into()
    } else {
        llvm_type(&f.result)?
    };
    let suffix = column.map(self::suffix).unwrap_or_default();
    if column.is_some() && method == "push" {
        args.push("i64 %initial".into());
    }
    let mut input = if method == "set" { "%a2" } else { "%a1" }.to_owned();
    if let Some(mask) = column.filter(|&mask| mask != 0) {
        let fields =
            crate::puro::regions::leaves(logical, &f.classes).ok_or("invalid PURO row type")?;
        let kept = fields
            .iter()
            .enumerate()
            .filter(|(i, _)| mask >> i & 1 == 1)
            .map(|(_, leaf)| Ok((indices(&leaf.path), llvm_type(&Type::Integer(leaf.ty))?)))
            .collect::<Result<Vec<_>, String>>()?;
        if kept.is_empty() || kept.len() != mask.count_ones() as usize {
            return Err("invalid PURO row mask".into());
        }
        // Packed LLVM structs have no padding, even for mixed integer widths.
        let compact = if kept.len() == 1 {
            kept[0].1.clone()
        } else {
            format!(
                "<{{ {} }}>",
                kept.iter()
                    .map(|(_, ty)| ty.as_str())
                    .collect::<Vec<_>>()
                    .join(", ")
            )
        };
        match method {
            "push" | "set" => {
                let mut row = "poison".to_owned();
                for (rank, (path, ty)) in kept.iter().enumerate() {
                    let field = format!("%field{rank}");
                    writeln!(loads, "  {field} = extractvalue {element} {input}, {path}").unwrap();
                    if kept.len() == 1 {
                        row = field;
                    } else {
                        writeln!(
                            loads,
                            "  %pack{rank} = insertvalue {compact} {row}, {ty} {field}, {rank}"
                        )
                        .unwrap();
                        row = format!("%pack{rank}");
                    }
                }
                input = row;
            }
            "at" | "__index_write" if f.result_view.is_some() => (),
            _ => return Err("unsupported PURO column operation".into()),
        }
        element = compact;
    }
    let mut out = format!(
        "define internal {result} @clust.f{id}{suffix}(ptr %fault, {}) {{\nentry:\n",
        args.join(", ")
    );
    out.push_str(&loads);
    writeln!(out,"  %lenp = getelementptr {LAYOUT}, ptr %a0, i32 0, i32 1\n  %capp = getelementptr {LAYOUT}, ptr %a0, i32 0, i32 2").unwrap();
    match method {
        "$init" => writeln!(out, "  store {LAYOUT} zeroinitializer, ptr %a0\n  ret i8 0").unwrap(),
        "$drop" => {
            declarations.insert("declare void @free(ptr)".into());
            out.push_str("  %data = load ptr, ptr %a0\n");
            if let Some(drop) = drop {
                destroy_prefix(&mut out, &element, drop);
            }
            out.push_str("  call void @free(ptr %data)\n  ret i8 0\n");
        }
        "len" | "capacity" => {
            let field = if method == "len" { "lenp" } else { "capp" };
            writeln!(out, "  %n = load i64, ptr %{field}\n  ret i64 %n").unwrap();
        }
        "clear" => {
            if let Some(drop) = drop {
                out.push_str("  %data = load ptr, ptr %a0\n");
                destroy_prefix(&mut out, &element, drop);
            } else {
                out.push_str("  store i64 0, ptr %lenp\n");
            }
            out.push_str("  ret i8 0\n");
        }
        "at" | "__index_write" | "set" => {
            out.push_str("  %n = load i64, ptr %lenp\n  %valid = icmp ult i64 %a1, %n\n  br i1 %valid, label %access, label %fail\naccess:\n  %data = load ptr, ptr %a0\n");
            writeln!(out, "  %slot = getelementptr {element}, ptr %data, i64 %a1").unwrap();
            if method == "set" {
                // OwnedBuffer.set returns the displaced value. Publish the new
                // owner first, so unwinding still sees a fully live prefix.
                if let Some(drop) = drop {
                    writeln!(
                        out,
                        "  %old = load {element}, ptr %slot
  store {element} {input}, ptr %slot
  %old_slot = alloca {element}
  store {element} %old, ptr %old_slot
  call i8 @clust.f{drop}(ptr %fault, ptr %old_slot)
  ret i8 0"
                    )
                    .unwrap();
                } else {
                    writeln!(out, "  store {element} {input}, ptr %slot\n  ret i8 0").unwrap();
                }
            } else if f.result_view.is_some() {
                out.push_str("  ret ptr %slot\n");
            } else {
                writeln!(out, "  %v = load {element}, ptr %slot\n  ret {element} %v").unwrap();
            }
            out.push_str("fail:\n  store i1 true, ptr %fault\n");
            if let Some(drop) = drop.filter(|_| method == "set") {
                discard(&mut out, &element, &input, drop);
            }
            writeln!(out, "  ret {result} zeroinitializer").unwrap();
        }
        "swap" => {
            writeln!(
                out,
                "  %n = load i64, ptr %lenp
  %aok = icmp ult i64 %a1, %n
  %bok = icmp ult i64 %a2, %n
  %valid = and i1 %aok, %bok
  br i1 %valid, label %access, label %fail
access:
  %data = load ptr, ptr %a0
  %left = getelementptr {element}, ptr %data, i64 %a1
  %right = getelementptr {element}, ptr %data, i64 %a2
  %x = load {element}, ptr %left
  %y = load {element}, ptr %right
  store {element} %y, ptr %left
  store {element} %x, ptr %right
  ret i8 0
fail:
  store i1 true, ptr %fault
  ret i8 0"
            )
            .unwrap();
        }
        "pop" => {
            out.push_str("  %n = load i64, ptr %lenp\n  %empty = icmp eq i64 %n, 0\n  br i1 %empty, label %none, label %some\nnone:\n");
            writeln!(out,"  ret {result} zeroinitializer\nsome:\n  %last = sub i64 %n, 1\n  store i64 %last, ptr %lenp\n  %data = load ptr, ptr %a0\n  %slot = getelementptr {element}, ptr %data, i64 %last\n  %value = load {element}, ptr %slot\n  %tag = insertvalue {result} zeroinitializer, i32 1, 0\n  %option = insertvalue {result} %tag, {element} %value, 2, 0\n  ret {result} %option").unwrap();
        }
        "push" | "reserve" => {
            declarations.insert("declare ptr @realloc(ptr, i64)".into());
            declarations
                .insert("declare { i64, i1 } @llvm.umul.with.overflow.i64(i64, i64)".into());
            out.push_str("  %n = load i64, ptr %lenp\n  %cap = load i64, ptr %capp\n");
            let capacity = if method == "push" {
                let initial = if column.is_some() { "%initial" } else { "4" };
                // A proven count above four is passed only for one push
                // with exactly that many executions from an empty owner.
                // Keep geometric growth for other callers of this method.
                if column.is_some() {
                    out.push_str("  %exact = icmp ugt i64 %initial, 4\n  %first = icmp eq i64 %n, 0\n  %atcap = icmp eq i64 %n, %cap\n  %full = select i1 %exact, i1 %first, i1 %atcap\n  %pooled = icmp eq i64 %initial, 0\n");
                } else {
                    out.push_str("  %full = icmp eq i64 %n, %cap\n");
                }
                let fixed = if column.is_some() { "%pooled" } else { "false" };
                writeln!(out,"  br i1 %full, label %grow, label %ready\ngrow:\n  %too_big = icmp ugt i64 %cap, 9223372036854775807\n  %blocked = or i1 %too_big, {fixed}\n  br i1 %blocked, label %fail, label %double\ndouble:\n  %twice = shl i64 %cap, 1\n  %empty = icmp eq i64 %cap, 0\n  %newcap = select i1 %empty, i64 {initial}, i64 %twice").unwrap();
                "%newcap"
            } else {
                out.push_str("  %fits = icmp ule i64 %a1, %cap\n  br i1 %fits, label %ready, label %grow\ngrow:\n");
                "%a1"
            };
            writeln!(out,"  %size = ptrtoint ptr getelementptr ({element}, ptr null, i64 1) to i64\n  %pair = call {{ i64, i1 }} @llvm.umul.with.overflow.i64(i64 {capacity}, i64 %size)\n  %bytes = extractvalue {{ i64, i1 }} %pair, 0\n  %overflow = extractvalue {{ i64, i1 }} %pair, 1\n  br i1 %overflow, label %fail, label %allocate\nallocate:\n  %old = load ptr, ptr %a0\n  %new = call ptr @realloc(ptr %old, i64 %bytes)\n  %null = icmp eq ptr %new, null\n  br i1 %null, label %fail, label %commit\ncommit:\n  store ptr %new, ptr %a0\n  store i64 {capacity}, ptr %capp\n  br label %ready\nready:").unwrap();
            if method == "push" {
                writeln!(out,"  %data = load ptr, ptr %a0\n  %slot = getelementptr {element}, ptr %data, i64 %n\n  store {element} {input}, ptr %slot\n  %next = add i64 %n, 1\n  store i64 %next, ptr %lenp").unwrap();
            }
            out.push_str("  ret i8 0\nfail:\n  store i1 true, ptr %fault\n");
            if let Some(drop) = drop.filter(|_| method == "push") {
                discard(&mut out, &element, &input, drop);
            }
            out.push_str("  ret i8 0\n");
        }
        _ => return Err("unsupported native Vec method".into()),
    }
    out.push_str("}\n");
    Ok(out)
}

// No call to realloc may receive a stack address. The post-ABI graph
// check proves both the reservation and every increment fit the slot.
pub(super) fn stack_growth(
    b: &mut super::Body<'_>,
    root: usize,
    op: &crate::mir::Operation,
) -> Result<String, String> {
    let crate::mir::Operation::Call(id, args) = op else {
        return Err("invalid stack growth operation".into());
    };
    let name = &b.functions[*id].name;
    if name.starts_with("$core_vec.push$") {
        let (ty, value) = b.operand(&args[1])?;
        let len = b.tmp(format!(
            "getelementptr {LAYOUT}, ptr %puro.view{root}, i32 0, i32 1"
        ));
        let i = b.tmp(format!("load i64, ptr {len}"));
        let slot = b.tmp(format!(
            "getelementptr {ty}, ptr %puro.stack{root}, i64 {i}"
        ));
        writeln!(b.out, "  store {ty} {value}, ptr {slot}").unwrap();
        let next = b.tmp(format!("add nuw i64 {i}, 1"));
        writeln!(b.out, "  store i64 {next}, ptr {len}").unwrap();
    } else if !name.starts_with("$core_vec.reserve$") {
        return Err("invalid stack growth target".into());
    }
    Ok("0".into())
}
