//! Keep fixed storage for literals that need no vector operations. Propagate
//! growable representation requirements back through lexical bindings before
//! the checker fixes the receiver type. Copies share a type, never storage.
use super::*;

#[derive(Default)]
pub(super) struct Arrays {
    bindings: BTreeMap<(usize, String), usize>,
    roots: Vec<Root>,
    pub(super) parameters: BTreeMap<String, Vec<(usize, Type)>>,
}

struct Root {
    element: Option<Type>,
    grow: bool,
}

fn element_type(expr: &Expr) -> Option<Type> {
    let name = match &expr.kind {
        ExprKind::Literal(Literal::Integer(n)) if n.ends_with("u64") => "u64",
        ExprKind::Literal(Literal::Integer(_)) => "i32",
        ExprKind::Literal(Literal::String(_)) => "string",
        ExprKind::Literal(Literal::Bool(_)) => "bool",
        ExprKind::Literal(Literal::Char(_)) => "char",
        ExprKind::Literal(Literal::Float(_)) => "f64",
        ExprKind::New { ty, .. } | ExprKind::Construct { ty, .. } | ExprKind::Cast { ty, .. } => {
            return Some(ty.clone())
        }
        ExprKind::Group(x)
        | ExprKind::Unary {
            operator: "-",
            value: x,
        } => return element_type(x),
        _ => return None,
    };
    Some(Type {
        kind: TypeKind::Named {
            path: vec![name.into()],
            arguments: vec![],
        },
        span: expr.span,
    })
}

pub(super) fn vector_method(name: &str) -> bool {
    matches!(
        name,
        "push"
            | "pop"
            | "reserve"
            | "capacity"
            | "clear"
            | "drop_last"
            | "at"
            | "set"
            | "len"
            | "is_empty"
            | "insert"
            | "remove"
            | "swap"
            | "reverse"
            | "extend"
            | "contains"
            | "retain"
    )
}

impl Rewrite<'_> {
    fn array_root(&self, value: &Expr) -> Option<usize> {
        match &value.kind {
            ExprKind::Name(n) => {
                let scope = self.scopes.iter().rposition(|s| s.contains(n))?;
                self.arrays.bindings.get(&(scope, n.clone())).copied()
            }
            ExprKind::Group(inner) => self.array_root(inner),
            ExprKind::Call {
                callee, arguments, ..
            } if arguments.is_empty() => {
                if let ExprKind::Member { value, name } = &callee.kind {
                    if name == "copy" || name == "clone" {
                        return self.array_root(value);
                    }
                }
                None
            }
            _ => None,
        }
    }

    pub(super) fn array_binding(
        &mut self,
        pattern: &Pattern,
        ty: Option<&Type>,
        value: &Expr,
    ) -> Option<usize> {
        let PatternKind::Binding { name, .. } = &pattern.kind else {
            return None;
        };
        let key = (self.scopes.len() - 1, name.clone());
        let mut literal = None;
        let root = if let ExprKind::Array(items) = &value.kind {
            if ty.is_some() {
                None
            } else {
                literal = Some(self.arrays.roots.len());
                self.arrays.roots.push(Root {
                    element: items.first().and_then(element_type),
                    grow: false,
                });
                literal
            }
        } else {
            self.array_root(value)
        };
        if let Some(id) = root {
            self.arrays.bindings.insert(key, id);
        } else {
            self.arrays.bindings.remove(&key);
        }
        literal
    }

    pub(super) fn array_receiver(&mut self, callee: &Expr, args: &[Expr]) {
        let ExprKind::Member { value, name } = &callee.kind else {
            return;
        };
        if !vector_method(name) {
            return;
        }
        let Some(id) = self.array_root(value) else {
            return;
        };
        let root = &mut self.arrays.roots[id];
        root.grow = true;
        if matches!(name.as_str(), "push" | "insert") && root.element.is_none() {
            root.element = args.last().and_then(element_type);
        }
    }

    pub(super) fn array_result(&mut self, value: &Expr) {
        if let Some(ty) = self.result_type.clone() {
            self.expect_array(value, &ty);
        }
    }
    pub(super) fn expect_array(&mut self, value: &Expr, ty: &Type) {
        let Some(id) = self.array_root(value) else {
            return;
        };
        if let TypeKind::Named { path, arguments } = &ty.kind {
            if path == &["$core_vec"] {
                if let [TypeArgument::Type(item)] = arguments.as_slice() {
                    self.arrays.roots[id].grow = true;
                    self.arrays.roots[id].element = Some(item.clone());
                }
            }
        }
    }
}

impl Arrays {
    pub(super) fn vector(&self, id: usize, span: Span) -> Option<Type> {
        let root = &self.roots[id];
        if !root.grow {
            return None;
        }
        Some(Type {
            kind: TypeKind::Named {
                path: vec!["$core_vec".into()],
                arguments: vec![TypeArgument::Type(root.element.clone()?)],
            },
            span,
        })
    }
    pub(super) fn leave(&mut self, depth: usize) {
        self.bindings.retain(|(scope, _), _| *scope < depth);
    }
}
