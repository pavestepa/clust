//! Contracts reserved by the module linker for bundled byte operations.
//! Unknown signatures always keep the normal verified implementation.
use crate::{
    hir::Type,
    mir::{loans::Access, Function},
};
use clust_semantics::IntegerType;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum BytePlan {
    Match,
    Find,
    Text,
    Zeros,
    Append,
    Copy,
}

#[derive(Clone, Copy)]
enum Arg {
    Read,
    Write,
    Count,
    Byte,
    Text,
}

impl BytePlan {
    pub(crate) fn select(f: &Function) -> Option<Self> {
        if f.foreign_import.is_some()
            || f.c_export.is_some()
            || f.async_effect
            || f.result_view.is_some()
        {
            return None;
        }
        use Arg::*;
        let (plan, signature): (Self, &[Arg]) = match f.name.as_str() {
            "$core_bytes_scanByte" => (Self::Find, &[Read, Count, Byte]),
            "$core_bytes_matchText" => (Self::Match, &[Read, Count, Text]),
            "$core_bytes_pushText" => (Self::Text, &[Write, Text]),
            "$core_bytes_appendZeros" => (Self::Zeros, &[Write, Count]),
            "$core_bytes_appendRange" => (Self::Append, &[Write, Read, Count, Count]),
            "$core_bytes_copyRange" => (Self::Copy, &[Write, Count, Read, Count, Count]),
            _ => return None,
        };
        let result = match plan {
            Self::Match => Type::Bool,
            Self::Find => Type::Integer(IntegerType::Usize),
            _ => Type::Unit,
        };
        if f.result != result || f.parameters.len() != signature.len() {
            return None;
        }
        for (&p, kind) in f.parameters.iter().zip(signature) {
            let local = &f.locals[p];
            let valid = match kind {
                Read => f.byte_buffer(p) && local.view == Some(Access::Readonly),
                Write => f.byte_buffer(p) && local.view == Some(Access::Mutable),
                Byte => local.view.is_none() && local.ty == Type::Integer(IntegerType::U8),
                Count => local.view.is_none() && local.ty == Type::Integer(IntegerType::Usize),
                Text => local.view.is_none() && local.ty == Type::Str,
            };
            if !valid {
                return None;
            }
        }
        Some(plan)
    }
}
