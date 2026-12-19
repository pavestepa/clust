//! Show the checker-selected parameter mode at the source argument.
use super::analysis::Analysis;
use clust_core::{hir::*, mir::loans::Access};
use serde_json::json;
pub fn collect(out: &mut Analysis, p: &Program, ids: &[Option<String>]) {
    for f in &p.functions {
        block(&f.body, &mut |e| {
            let (id, args) = match &e.kind {
                ExprKind::CallIndirect(callee, args, _) => {
                    if let Type::Function { parameters, .. } = &callee.ty {
                        for (a, (mutable, _)) in args.iter().zip(parameters) {
                            if *mutable {
                                argument(out, ids, a);
                            }
                        }
                    }
                    return;
                }
                ExprKind::New {
                    constructor: id,
                    arguments: args,
                }
                | ExprKind::Call(id, args)
                | ExprKind::BorrowedCall {
                    function: id,
                    arguments: args,
                    ..
                }
                | ExprKind::StorageCall {
                    function: id,
                    arguments: args,
                    ..
                } => (*id, args),
                _ => return,
            };
            let target = &p.functions[id];
            let parameters =
                &target.parameters[target.parameters.len().saturating_sub(args.len())..];
            for (a, param) in args.iter().zip(parameters) {
                let local = &target.locals[*param];
                if local.name == "self" || !(local.mutable || local.view == Some(Access::Mutable)) {
                    continue;
                }
                argument(out, ids, a);
            }
        })
    }
}
fn argument(out: &mut Analysis, ids: &[Option<String>], a: &Expr) {
    let span = a.span.source_origin();
    let Some(Some(u)) = ids.get(span.source.0) else {
        return;
    };
    let d = &out.files[u];
    let first = d.words.partition_point(|w| w.end <= span.start);
    if d.words.get(first).is_none_or(|w| w.start != span.start)
        || first == 0
        || !matches!(d.word(first - 1), "(" | ",")
    {
        return;
    }
    let hint = json!({"position":d.pos(span.start)});
    let hints = out.hints.entry(u.clone()).or_default();
    if !hints.contains(&hint) {
        hints.push(hint)
    }
}
fn block(b: &Block, f: &mut impl FnMut(&Expr)) {
    statements(&b.statements, f)
}
fn statements(items: &[Statement], f: &mut impl FnMut(&Expr)) {
    for item in items {
        match item {
            Statement::Initialize(_, e) | Statement::Evaluate(e) | Statement::Return(Some(e)) => {
                walk(e, f)
            }
            _ => {}
        }
    }
}
fn walk(e: &Expr, f: &mut impl FnMut(&Expr)) {
    use ExprKind::*;
    f(e);
    match &e.kind {
        StoreView(x)
        | StoredView(x)
        | Take(x)
        | Tag(x)
        | Payload(x, _)
        | Unary(_, x)
        | Cast(x)
        | Field(x, _)
        | ArgumentView { place: x, .. }
        | Borrow { place: x, .. } => walk(x, f),
        Identity(a, b)
        | Binary(_, a, b)
        | Index(a, b)
        | Assign {
            place: a, value: b, ..
        } => {
            walk(a, f);
            walk(b, f)
        }
        Tuple(args)
        | Array(args)
        | Call(_, args)
        | StorageCall {
            arguments: args, ..
        }
        | BorrowedCall {
            arguments: args, ..
        }
        | New {
            arguments: args, ..
        }
        | Enum { fields: args, .. } => {
            for a in args {
                walk(a, f)
            }
        }
        CallIndirect(c, args, _) => {
            walk(c, f);
            for a in args {
                walk(a, f)
            }
        }
        Block(b) => block(b, f),
        If { condition, yes, no } => {
            walk(condition, f);
            block(yes, f);
            if let Some(b) = no {
                block(b, f)
            }
        }
        While { condition, body } => {
            walk(condition, f);
            block(body, f)
        }
        Match(arms) => {
            for a in arms {
                statements(&a.guard_bindings, f);
                walk(&a.condition, f);
                statements(&a.bindings, f);
                if let Some(g) = &a.guard {
                    walk(g, f)
                }
                block(&a.body, f)
            }
        }
        View(_) | Value(_) | Local(_) => {}
    }
}

// A rejected argument has no checked call. Keep showing the expected
// modifier while the user is editing an expression or fixing an error.
pub fn source(index: &crate::symbols::Index, u: &str, hints: &mut Vec<serde_json::Value>) {
    let d = &index.docs[u];
    for open in 1..d.words.len() {
        if d.word(open) != "(" {
            continue;
        }
        let Some(s) = index.resolve(u, open - 1) else {
            continue;
        };
        if !matches!(s.kind, 2 | 3)
            || (s.uri == u && s.i == open - 1)
            || !s.params.iter().any(|p| p.starts_with("var "))
        {
            continue;
        }
        let mut depth = 0;
        let mut param = 0;
        let mut start = open + 1;
        for j in open + 1..d.words.len() {
            if j == start
                && !matches!(d.word(j), ")" | "," | ";")
                && s.params.get(param).is_some_and(|p| p.starts_with("var "))
            {
                let hint = json!({"position":d.pos(d.words[j].start)});
                if !hints.contains(&hint) {
                    hints.push(hint);
                }
            }
            match d.word(j) {
                "(" | "[" | "{" => depth += 1,
                ")" | "]" | "}" if depth == 0 => break,
                ")" | "]" | "}" => depth -= 1,
                ";" if depth == 0 => break,
                "," if depth == 0 => {
                    param += 1;
                    start = j + 1;
                }
                _ => {}
            }
        }
    }
}
