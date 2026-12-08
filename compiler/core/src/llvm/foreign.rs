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
        .any(|p| !scalar(&f.locals[*p].ty) || f.locals[*p].view.is_some())
        || !(scalar(&f.result) || f.result == Type::Unit)
        || f.async_effect
    {
        return Err("unsupported scalar LLVM import signature".into());
    }
    let symbol = &import.path;
    let ret = llvm_type(&f.result)?;
    let c_ret = if f.result == Type::Unit { "void" } else { &ret };
    let types = f
        .parameters
        .iter()
        .map(|p| llvm_type(&f.locals[*p].ty))
        .collect::<Result<Vec<_>, _>>()?;
    let args = types
        .iter()
        .enumerate()
        .map(|(i, t)| format!("{t} %a{i}"))
        .collect::<Vec<_>>();
    declarations.insert(format!("declare {c_ret} @{symbol}({})", types.join(", ")));
    let params = std::iter::once("ptr %fault".to_owned())
        .chain(args.iter().cloned())
        .collect::<Vec<_>>()
        .join(", ");
    let call = format!("call {c_ret} @{symbol}({})", args.join(", "));
    let body = if f.result == Type::Unit {
        format!("{call}\n  ret i8 0")
    } else {
        format!("%result = {call}\n  ret {ret} %result")
    };
    Ok(format!(
        "define internal {ret} @clust.f{id}({params}) {{\n  {body}\n}}\n"
    ))
}
