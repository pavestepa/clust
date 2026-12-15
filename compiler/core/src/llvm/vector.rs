//! Contiguous native storage for vectors of plain elements. The COLI contract
//! for at/at_mut keeps an element view inside its allocation's lifetime.
use super::*;

pub(super) const LAYOUT: &str = "{ ptr, i64, i64 }";

pub(super) fn is_vector(ty: &Type) -> bool {
    matches!(ty,Type::Class{name,..} if name.starts_with("$core_vec<"))
}

pub(super) fn element_type(f: &Function) -> Option<&Type> {
    f.vector_element(*f.parameters.first()?)
}

pub(super) fn method(
    element: &Type,
    f: &Function,
    id: usize,
    column: Option<usize>,
    declarations: &mut std::collections::BTreeSet<String>,
) -> Result<String, String> {
    if zero_sized_field(element) {
        return Err("zero-sized Vec needs capacity-only storage".into());
    }
    let logical = element;
    let mut element = llvm_type(element)?;
    let method = f
        .name
        .trim_start_matches("$core_vec.")
        .split("$g")
        .next()
        .unwrap();
    // Direct calls pass large plain values by address, including the
    // element arguments of push and set. Load before any possible growth.
    let mut loads = String::new();
    let args = f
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
    let mut suffix = String::new();
    let mut input = if method == "set" { "%a2" } else { "%a1" };
    if let Some(index) = column {
        let Type::Tuple(fields) = logical else {
            return Err("invalid PURO column type".into());
        };
        match method {
            "push" | "set" => {
                writeln!(loads, "  %item = extractvalue {element} {input}, {index}").unwrap();
                input = "%item";
            }
            "at" if f.result_view.is_some() => (),
            _ => return Err("unsupported PURO column operation".into()),
        }
        element = llvm_type(fields.get(index).ok_or("invalid PURO column index")?)?;
        suffix = format!(".column{index}");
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
            out.push_str("  %data = load ptr, ptr %a0\n  call void @free(ptr %data)\n  ret i8 0\n");
        }
        "len" | "capacity" => {
            let field = if method == "len" { "lenp" } else { "capp" };
            writeln!(out, "  %n = load i64, ptr %{field}\n  ret i64 %n").unwrap();
        }
        "clear" => out.push_str("  store i64 0, ptr %lenp\n  ret i8 0\n"),
        "at" | "at_mut" | "set" => {
            out.push_str("  %n = load i64, ptr %lenp\n  %valid = icmp ult i64 %a1, %n\n  br i1 %valid, label %access, label %fail\naccess:\n  %data = load ptr, ptr %a0\n");
            writeln!(out, "  %slot = getelementptr {element}, ptr %data, i64 %a1").unwrap();
            if method == "set" {
                writeln!(out, "  store {element} {input}, ptr %slot\n  ret i8 0").unwrap();
            } else if f.result_view.is_some() {
                out.push_str("  ret ptr %slot\n");
            } else {
                writeln!(out, "  %v = load {element}, ptr %slot\n  ret {element} %v").unwrap();
            }
            writeln!(
                out,
                "fail:\n  store i1 true, ptr %fault\n  ret {result} zeroinitializer"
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
                out.push_str("  %full = icmp eq i64 %n, %cap\n  br i1 %full, label %grow, label %ready\ngrow:\n  %too_big = icmp ugt i64 %cap, 9223372036854775807\n  br i1 %too_big, label %fail, label %double\ndouble:\n  %twice = shl i64 %cap, 1\n  %empty = icmp eq i64 %cap, 0\n  %newcap = select i1 %empty, i64 4, i64 %twice\n");
                "%newcap"
            } else {
                out.push_str("  %fits = icmp ule i64 %a1, %cap\n  br i1 %fits, label %ready, label %grow\ngrow:\n");
                "%a1"
            };
            writeln!(out,"  %size = ptrtoint ptr getelementptr ({element}, ptr null, i64 1) to i64\n  %pair = call {{ i64, i1 }} @llvm.umul.with.overflow.i64(i64 {capacity}, i64 %size)\n  %bytes = extractvalue {{ i64, i1 }} %pair, 0\n  %overflow = extractvalue {{ i64, i1 }} %pair, 1\n  br i1 %overflow, label %fail, label %allocate\nallocate:\n  %old = load ptr, ptr %a0\n  %new = call ptr @realloc(ptr %old, i64 %bytes)\n  %null = icmp eq ptr %new, null\n  br i1 %null, label %fail, label %commit\ncommit:\n  store ptr %new, ptr %a0\n  store i64 {capacity}, ptr %capp\n  br label %ready\nready:").unwrap();
            if method == "push" {
                writeln!(out,"  %data = load ptr, ptr %a0\n  %slot = getelementptr {element}, ptr %data, i64 %n\n  store {element} {input}, ptr %slot\n  %next = add i64 %n, 1\n  store i64 %next, ptr %lenp").unwrap();
            }
            out.push_str("  ret i8 0\nfail:\n  store i1 true, ptr %fault\n  ret i8 0\n");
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
