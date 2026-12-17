//! A plain interface parameter is static sugar for an independently inferred
//! type parameter. It never introduces an erased value or shared ownership.
use super::*;
use std::collections::{BTreeMap, BTreeSet};

pub(super) fn prepare(module: &a::Module) -> a::Module {
    let interfaces: BTreeSet<_> = module
        .items
        .iter()
        .filter_map(|item| match &item.kind {
            a::ItemKind::Interface { name, .. } => Some(name.clone()),
            _ => None,
        })
        .collect();
    let forwarded = forwarding_summaries(module, &interfaces);
    let mut module = module.clone();
    for item in &mut module.items {
        match &mut item.kind {
            a::ItemKind::Function(function) if !function.c_abi => {
                function_parameters(function, &interfaces, &[]);
                if let Some(index) = forwarded.get(&function.name) {
                    function.result = function.parameters[*index].ty.clone().unwrap();
                }
                rewrite_values(&interfaces, &[], &function.generics).function(function);
            }
            a::ItemKind::Aggregate {
                generics, members, ..
            } => {
                for member in members {
                    let mut rewrite = rewrite_values(&interfaces, generics, &[]);
                    match member {
                        a::Member::Field { ty, .. } => rewrite.ty(ty),
                        a::Member::Constructor {
                            parameters, body, ..
                        } => {
                            for parameter in parameters {
                                if let Some(ty) = &mut parameter.ty {
                                    rewrite.ty(ty);
                                }
                            }
                            rewrite.block(body);
                        }
                        a::Member::Destructor(body) => rewrite.block(body),
                        a::Member::Const { ty, value, .. } => {
                            rewrite.ty(ty);
                            rewrite.expr(value);
                        }
                        a::Member::Method { function, .. } => {
                            function_parameters(function, &interfaces, generics);
                            rewrite_values(&interfaces, generics, &function.generics)
                                .function(function);
                        }
                    }
                }
            }
            a::ItemKind::Interface {
                generics, methods, ..
            } => {
                for method in methods {
                    function_parameters(method, &interfaces, generics);
                    rewrite_values(&interfaces, generics, &method.generics).function(method);
                }
            }
            a::ItemKind::Enum {
                generics, variants, ..
            } => {
                let mut rewrite = rewrite_values(&interfaces, generics, &[]);
                for variant in variants {
                    match &mut variant.fields {
                        a::VariantFields::Tuple(fields) => {
                            for ty in fields {
                                rewrite.ty(ty);
                            }
                        }
                        a::VariantFields::Named(fields) => {
                            for (_, ty) in fields {
                                rewrite.ty(ty);
                            }
                        }
                        a::VariantFields::Unit => {}
                    }
                }
            }
            a::ItemKind::Const { ty, value, .. } => {
                let mut rewrite = rewrite_values(&interfaces, &[], &[]);
                rewrite.ty(ty);
                rewrite.expr(value);
            }
            _ => {}
        }
    }
    module
}
fn function_parameters(
    function: &mut a::Function,
    interfaces: &BTreeSet<String>,
    outer: &[a::Generic],
) {
    let shadowed: BTreeSet<_> = function
        .generics
        .iter()
        .chain(outer)
        .map(|generic| generic.name.clone())
        .collect();
    for (index, parameter) in function.parameters.iter_mut().enumerate() {
        let Some(ty) = &mut parameter.ty else {
            continue;
        };
        let a::TypeKind::Named { path, .. } = &ty.kind else {
            continue;
        };
        let interface = path.join("::");
        if !interfaces.contains(&interface) || shadowed.contains(&interface) {
            continue;
        }
        let name = format!("$interface-parameter-{index}");
        function.generics.push(a::Generic {
            name: name.clone(),
            kind: a::GenericKind::Type {
                constraints: vec![ty.clone()],
                default: None,
            },
            span: parameter.span,
        });
        ty.kind = a::TypeKind::Named {
            path: vec![name],
            arguments: vec![],
        };
    }
}

/// Infer the result identity of transparent forwarding functions. Resolve a
/// call chains to a fixed point. A self call can use the single candidate
/// parameter when all return paths preserve that identity.
fn forwarding_summaries(
    module: &a::Module,
    interfaces: &BTreeSet<String>,
) -> BTreeMap<String, usize> {
    let mut known = BTreeMap::new();
    loop {
        let before = known.len();
        for item in &module.items {
            let a::ItemKind::Function(f) = &item.kind else {
                continue;
            };
            if f.c_abi || known.contains_key(&f.name) {
                continue;
            }
            let a::TypeKind::Named { path, arguments } = &f.result.kind else {
                continue;
            };
            if !arguments.is_empty()
                || !interfaces.contains(&path.join("::"))
                || f.generics
                    .iter()
                    .any(|g| path == std::slice::from_ref(&g.name))
            {
                continue;
            }
            let Some(body) = &f.body else { continue };
            let mut origins = BTreeMap::new();
            for (index, p) in f.parameters.iter().enumerate() {
                let a::PatternKind::Binding { name, .. } = &p.pattern.kind else {
                    continue;
                };
                origins.insert(
                    name.clone(),
                    p.ty.as_ref()
                        .is_some_and(|ty| ty.kind == f.result.kind)
                        .then_some(index),
                );
            }
            let mut calls = known.clone();
            let mut candidates = origins.values().flatten();
            if let Some(index) = candidates.next() {
                if candidates.next().is_none() {
                    // Induction hypothesis for a self call. Every returning
                    // branch must independently preserve the same parameter.
                    calls.insert(f.name.clone(), *index);
                }
            }
            if let Some(index) = forwarded_block(body, &origins, &calls) {
                known.insert(f.name.clone(), index);
            }
        }
        if known.len() == before {
            return known;
        }
    }
}

type Origins = BTreeMap<String, Option<usize>>;

fn forwarded_block(
    block: &a::Block,
    parent: &Origins,
    calls: &BTreeMap<String, usize>,
) -> Option<usize> {
    let (last, prefix) = block.statements.split_last()?;
    let mut locals = parent.clone();
    for stmt in prefix {
        let a::StatementKind::Binding {
            mutable: false,
            pattern,
            ty: None,
            value,
        } = &stmt.kind
        else {
            return None;
        };
        let a::PatternKind::Binding { name, .. } = &pattern.kind else {
            return None;
        };
        let index = forwarded_expr(value, &locals, calls)?;
        locals.insert(name.clone(), Some(index));
    }
    match &last.kind {
        a::StatementKind::Return(Some(value)) | a::StatementKind::Expression(value) => {
            forwarded_expr(value, &locals, calls)
        }
        _ => None,
    }
}

fn forwarded_expr(
    expr: &a::Expr,
    locals: &Origins,
    calls: &BTreeMap<String, usize>,
) -> Option<usize> {
    match &expr.kind {
        a::ExprKind::Name(name) => locals.get(name).copied().flatten(),
        a::ExprKind::Group(value) => forwarded_expr(value, locals, calls),
        a::ExprKind::Branch(block) => forwarded_block(block, locals, calls),
        a::ExprKind::If {
            condition,
            then_block,
            else_branch: Some(other),
        } if simple_operand(condition) => {
            let first = forwarded_block(then_block, locals, calls)?;
            (forwarded_expr(other, locals, calls)? == first).then_some(first)
        }
        a::ExprKind::Call {
            callee, arguments, ..
        } => {
            let a::ExprKind::Name(name) = &callee.kind else {
                return None;
            };
            if locals.contains_key(name) {
                return None;
            }
            let index = *calls.get(name)?;
            if !arguments
                .iter()
                .enumerate()
                .all(|(i, arg)| i == index || simple_operand(arg))
            {
                return None;
            }
            forwarded_expr(arguments.get(index)?, locals, calls)
        }
        _ => None,
    }
}

// Other arguments and branch conditions must not contain an early return
// or mutate the proven binding before it reaches the result.
fn simple_operand(expr: &a::Expr) -> bool {
    match &expr.kind {
        a::ExprKind::Name(_) | a::ExprKind::Literal(_) => true,
        a::ExprKind::Group(value) | a::ExprKind::Unary { value, .. } => simple_operand(value),
        a::ExprKind::Binary { left, right, .. } => simple_operand(left) && simple_operand(right),
        _ => false,
    }
}

fn rewrite_values(
    interfaces: &BTreeSet<String>,
    outer: &[a::Generic],
    inner: &[a::Generic],
) -> generics::substitute::Substitution {
    let mut rewrite = generics::substitute::Substitution::default();
    rewrite.interfaces = interfaces
        .iter()
        .filter(|name| !outer.iter().chain(inner).any(|g| &g.name == *name))
        .cloned()
        .collect();
    rewrite
}
