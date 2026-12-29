//! C ABI shims isolate the external signature from the internal fault channel.
use super::*;
use crate::hir::{ForeignAbi, ForeignImport};

pub(super) fn wrapper(
    id: usize,
    f: &Function,
    import: &ForeignImport,
    declarations: &mut std::collections::BTreeSet<String>,
) -> Result<String, String> {
    if !matches!(import.abi, ForeignAbi::C { .. }) {
        return Err("expected a C ABI import".into());
    }
    let scalar = |ty: &Type| {
        matches!(ty,Type::Integer(i) if matches!(i.bits(),32|64))
            || matches!(ty, Type::F32 | Type::F64)
    };
    if f.parameters
        .iter()
        .any(|p| !f.byte_buffer(*p) && (!scalar(&f.locals[*p].ty) || f.locals[*p].view.is_some()))
        || !(scalar(&f.result) || f.result == Type::Unit)
        || f.async_effect
    {
        return Err("unsupported scalar LLVM import signature".into());
    }
    let symbol = &import.path;
    let ret = llvm_type(&f.result)?;
    let c_ret = if f.result == Type::Unit { "void" } else { &ret };
    let mut types = Vec::new();
    let mut args = Vec::new();
    let mut params = vec!["ptr %fault".to_owned()];
    let mut setup = String::new();
    for (i, &p) in f.parameters.iter().enumerate() {
        if f.byte_buffer(p) {
            // Pass only the initialized interval. The foreign contract forbids
            // resizing the allocation or retaining the address after return.
            params.push(format!("ptr %a{i}"));
            types.extend(["ptr".to_owned(), "i64".to_owned()]);
            writeln!(setup, "  %data{i} = load ptr, ptr %a{i}").unwrap();
            writeln!(
                setup,
                "  %lenp{i} = getelementptr {}, ptr %a{i}, i32 0, i32 1",
                vector::LAYOUT
            )
            .unwrap();
            writeln!(setup, "  %len{i} = load i64, ptr %lenp{i}").unwrap();
            args.extend([format!("ptr %data{i}"), format!("i64 %len{i}")]);
        } else {
            let ty = llvm_type(&f.locals[p].ty)?;
            types.push(ty.clone());
            args.push(format!("{ty} %a{i}"));
            params.push(format!("{ty} %a{i}"));
        }
    }
    declarations.insert(format!("declare {c_ret} @{symbol}({})", types.join(", ")));
    let params = params.join(", ");
    // Match the native C boundary. A foreign exception must never unwind
    // through the Clust fault and cleanup protocol.
    let call = format!("call {c_ret} @{symbol}({}) nounwind", args.join(", "));
    let body = if f.result == Type::Unit {
        format!("{call}\n  ret i8 0")
    } else {
        format!("%result = {call}\n  ret {ret} %result")
    };
    Ok(format!(
        "define internal {ret} @clust.f{id}({params}) {{\n{setup}  {body}\n}}\n"
    ))
}
