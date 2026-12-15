//! Hoist plain Array/Vec descriptors for read-only scalar kernels. The
//! descriptor is stable, but two inputs are allowed to share their data.
use super::*;
use mir::loans::Access;
use std::collections::{BTreeMap, BTreeSet};

#[derive(Default)]
pub(super) struct Reads {
    pub parameters: BTreeSet<usize>,
    sites: BTreeMap<usize, (usize, Read)>,
}

enum Read {
    Length,
    At(Operand, String),
}

impl Reads {
    pub fn analyze(f: &Function, functions: &[Function]) -> Self {
        let mut reads = Self::default();
        if !effects::numeric(&f.result)
            || f.result_view.is_some()
            || !f
                .parameters
                .iter()
                .any(|&p| vector::is_vector(&f.locals[p].ty))
            || f.locals.iter().any(|l| {
                l.view == Some(Access::Mutable)
                    || !(effects::numeric(&l.ty)
                        || (vector::is_vector(&l.ty) && l.view == Some(Access::Readonly)))
            })
        {
            return reads;
        }
        let mut candidates = Vec::new();
        for (block, bb) in f.blocks.iter().enumerate() {
            let Terminator::Evaluate {
                operation,
                destination,
                ..
            } = &bb.terminator
            else {
                continue;
            };
            if !destination.projections.is_empty() || f.parameters.contains(&destination.local) {
                return Self::default();
            }
            let (receiver, read) = match operation {
                Operation::Call(id, args) if functions[*id].name.starts_with("$core_vec.len$") => {
                    let [Operand::Address(place)] = args.as_slice() else {
                        return Self::default();
                    };
                    (place, Read::Length)
                }
                Operation::CallView {
                    function,
                    arguments,
                    ..
                } if functions[*function].name.starts_with("$core_vec.at$") => {
                    let [Operand::Address(place), index] = arguments.as_slice() else {
                        return Self::default();
                    };
                    let Some(element) = vector::element_type(&functions[*function]) else {
                        return Self::default();
                    };
                    if !effects::numeric(element)
                        || f.locals[destination.local].view != Some(Access::Readonly)
                    {
                        return Self::default();
                    }
                    let Ok(ty) = llvm_type(element) else {
                        return Self::default();
                    };
                    (place, Read::At(index.clone(), ty))
                }
                Operation::Copy(_)
                | Operation::Use(_)
                | Operation::Borrow(_)
                | Operation::Cast(..)
                | Operation::Binary(
                    "+" | "-" | "*" | "/" | "%" | "&" | "|" | "^" | "<" | "<=" | ">" | ">=" | "=="
                    | "!=",
                    ..,
                ) => continue,
                _ => return Self::default(),
            };
            candidates.push((block, receiver, read));
        }
        if candidates.is_empty() {
            return reads;
        }
        let origins = mir::provenance(f);
        for (block, receiver, read) in candidates {
            let roots = origins.places(block, receiver);
            if roots.len() != 1 {
                continue;
            }
            let root = roots.first().unwrap();
            let p = root.local;
            if root.projections.is_empty()
                && f.parameters.contains(&p)
                && vector::is_vector(&f.locals[p].ty)
                && f.locals[p].view == Some(Access::Readonly)
            {
                reads.parameters.insert(p);
                reads.sites.insert(block, (p, read));
            }
        }
        reads
    }

    pub fn indexed_i64(&self, block: usize) -> bool {
        matches!(self.sites.get(&block), Some((_, Read::At(_, ty))) if ty == "i64")
    }

    pub fn entry(&self, out: &mut String) {
        for p in &self.parameters {
            writeln!(out,"  %vec.lenp{p} = getelementptr {}, ptr %a{p}, i32 0, i32 1\n  %vec.len{p} = load i64, ptr %vec.lenp{p}\n  %vec.data{p} = load ptr, ptr %a{p}",vector::LAYOUT).unwrap();
        }
    }

    pub fn emit(
        &self,
        b: &mut Body<'_>,
        block: usize,
        unwind: usize,
    ) -> Result<Option<String>, String> {
        let Some((p, read)) = self.sites.get(&block) else {
            return Ok(None);
        };
        match read {
            Read::Length => Ok(Some(format!("%vec.len{p}"))),
            Read::At(index, ty) => {
                // Keep each failure on its original edge, even for unequal lengths.
                let (_, i) = b.operand(index)?;
                let valid = b.tmp(format!("icmp ult i64 {i}, %vec.len{p}"));
                writeln!(b.out,"  br i1 {valid}, label %vec.ok{block}, label %vec.fail{block}\nvec.fail{block}:\n  store i1 true, ptr %fault\n  br label %b{unwind}\nvec.ok{block}:").unwrap();
                Ok(Some(b.tmp(format!(
                    "getelementptr {ty}, ptr %vec.data{p}, i64 {i}"
                ))))
            }
        }
    }
}
