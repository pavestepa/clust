use super::{number, record, segments, span};
use clust_frontend::{ast::*, source::Span};

fn node(out: &mut Vec<u8>, kind: u8, flags: u8, location: Span, names: &[String], children: usize) {
    let mut payload = vec![kind, flags];
    span(&mut payload, location);
    number(&mut payload, names.len());
    number(&mut payload, children);
    record(out, 9, &payload);
    segments(out, names);
}

fn expression(out: &mut Vec<u8>, e: &Expr) {
    match &e.kind {
        ExprKind::Literal(Literal::Integer(s)) => {
            node(out, 10, 0, e.span, std::slice::from_ref(s), 0)
        }
        ExprKind::Name(s) => node(out, 11, 0, e.span, std::slice::from_ref(s), 0),
        ExprKind::Literal(Literal::Float(s)) => {
            node(out, 20, 0, e.span, std::slice::from_ref(s), 0)
        }
        ExprKind::Literal(Literal::String(s)) => {
            node(out, 21, 0, e.span, std::slice::from_ref(s), 0)
        }
        ExprKind::Literal(Literal::Char(c)) => node(out, 22, 0, e.span, &[c.to_string()], 0),
        ExprKind::Literal(Literal::Bool(b)) => node(out, 23, *b as u8, e.span, &[], 0),
        ExprKind::Unary { operator, value } => {
            node(out, 12, 0, e.span, &[operator.to_string()], 1);
            expression(out, value);
        }
        ExprKind::Binary {
            operator,
            left,
            right,
        }
        | ExprKind::Assign {
            operator,
            place: left,
            value: right,
        } => {
            let tag = if matches!(e.kind, ExprKind::Assign { .. }) {
                14
            } else {
                13
            };
            node(out, tag, 0, e.span, &[operator.to_string()], 2);
            expression(out, left);
            expression(out, right);
        }
        ExprKind::Group(value) => {
            node(out, 15, 0, e.span, &[], 1);
            expression(out, value);
        }
        ExprKind::Tuple(values) | ExprKind::Array(values) => {
            let tag = if matches!(e.kind, ExprKind::Tuple(_)) {
                16
            } else {
                17
            };
            node(out, tag, 0, e.span, &[], values.len());
            for v in values {
                expression(out, v);
            }
        }
        ExprKind::Member { value, name } => {
            node(out, 18, 0, e.span, std::slice::from_ref(name), 1);
            expression(out, value);
        }
        ExprKind::Match { value, arms } => {
            node(out, 44, 0, e.span, &[], arms.len() + 1);
            expression(out, value);
            for arm in arms {
                node(
                    out,
                    45,
                    0,
                    arm.span,
                    &[],
                    2 + usize::from(arm.guard.is_some()),
                );
                pattern(out, &arm.pattern);
                if let Some(guard) = &arm.guard {
                    expression(out, guard);
                }
                expression(out, &arm.value);
            }
        }
        ExprKind::Specialize { value, arguments } => specialize(out, e.span, value, arguments),
        ExprKind::Call {
            callee,
            types,
            arguments,
        } if !types.is_empty() => {
            node(out, 50, 0, e.span, &[], arguments.len() + 1);
            for arg in arguments {
                expression(out, arg);
            }
            specialize(out, e.span, callee, types);
        }
        ExprKind::Call {
            callee,
            types,
            arguments,
        } => {
            assert!(types.is_empty());
            node(out, 19, 0, e.span, &[], arguments.len() + 1);
            expression(out, callee);
            for v in arguments {
                expression(out, v);
            }
        }
        ExprKind::Index { value, index } => {
            node(out, 24, 0, e.span, &[], 2);
            expression(out, value);
            expression(out, index);
        }
        ExprKind::Cast { value, ty: t } => {
            node(out, 25, 0, e.span, &[], 2);
            expression(out, value);
            ty(out, t, 0);
        }
        ExprKind::If {
            condition,
            then_block,
            else_branch,
        } => {
            node(
                out,
                37,
                0,
                e.span,
                &[],
                2 + usize::from(else_branch.is_some()),
            );
            expression(out, condition);
            block(out, then_block);
            if let Some(v) = else_branch {
                expression(out, v);
            }
        }
        ExprKind::While { condition, body } => {
            node(out, 38, 0, e.span, &[], 2);
            expression(out, condition);
            block(out, body);
        }
        ExprKind::Branch(b) => {
            node(out, 39, 0, e.span, &[], 1);
            block(out, b);
        }
        ExprKind::Closure(f) => {
            assert_eq!(f.name, "$closure");
            assert_eq!(f.span, e.span);
            callable(out, f, 53, 0, &[]);
        }
        ExprKind::New { ty: t, arguments } => {
            node(out, 56, 0, e.span, &[], arguments.len() + 1);
            ty(out, t, 0);
            for arg in arguments {
                expression(out, arg);
            }
        }
        ExprKind::Construct { ty: t, fields } => {
            let names: Vec<_> = fields.iter().map(|(name, _)| name.clone()).collect();
            node(out, 59, 0, e.span, &names, fields.len() + 1);
            ty(out, t, 0);
            for (_, value) in fields {
                expression(out, value);
            }
        }
    }
}

fn ty(out: &mut Vec<u8>, t: &Type, mut flags: u8) {
    match &t.kind {
        TypeKind::Named { path, arguments } => {
            node(out, 1, flags, t.span, path, arguments.len());
            for arg in arguments {
                match arg {
                    TypeArgument::Type(v) => ty(out, v, 0),
                    TypeArgument::Const(e) => expression(out, e),
                }
            }
        }
        TypeKind::Tuple(fields) => {
            node(out, 2, flags, t.span, &[], fields.len());
            for value in fields {
                ty(out, value, 0);
            }
        }
        TypeKind::Function {
            unsafe_,
            async_effect,
            mutable_receiver,
            parameters,
            result,
        } => {
            flags |= *unsafe_ as u8 | (*async_effect as u8) << 1 | (*mutable_receiver as u8) << 2;
            node(out, 3, flags, t.span, &[], parameters.len() + 1);
            for (mutable, param) in parameters {
                ty(out, param, (*mutable as u8) << 3);
            }
            ty(out, result, 0);
        }
        TypeKind::Array { element, length } => {
            node(out, 9, flags, t.span, &[], 2);
            ty(out, element, 0);
            expression(out, length);
        }
        TypeKind::Pointer { mutable, pointee } => {
            node(out, 58, flags | *mutable as u8, t.span, &[], 1);
            ty(out, pointee, 0);
        }
    }
}

pub(super) fn enumeration(out: &mut Vec<u8>, generics: &[Generic], variants: &[Variant]) {
    let mut count = vec![];
    number(&mut count, generics.len() + variants.len());
    record(out, 10, &count);
    generics_nodes(out, generics);
    for v in variants {
        let mut names = vec![v.name.clone()];
        match &v.fields {
            VariantFields::Unit => node(out, 6, 0, v.span, &names, 0),
            VariantFields::Tuple(types) => {
                node(out, 7, 0, v.span, &names, types.len());
                for t in types {
                    ty(out, t, 0);
                }
            }
            VariantFields::Named(fields) => {
                names.extend(fields.iter().map(|(name, _)| name.clone()));
                node(out, 8, 0, v.span, &names, fields.len());
                for (_, t) in fields {
                    ty(out, t, 0);
                }
            }
        }
    }
}

pub(super) fn constant(out: &mut Vec<u8>, t: &Type, value: &Expr) {
    record(out, 11, &2u64.to_le_bytes());
    ty(out, t, 0);
    expression(out, value);
}

fn pattern(out: &mut Vec<u8>, p: &Pattern) {
    match &p.kind {
        PatternKind::Binding {
            name,
            mutable,
            by_ref,
        } => node(
            out,
            28,
            *mutable as u8 | (*by_ref as u8) << 1,
            p.span,
            std::slice::from_ref(name),
            0,
        ),
        PatternKind::Wildcard => node(out, 29, 0, p.span, &[], 0),
        PatternKind::Rest => node(out, 42, 0, p.span, &[], 0),
        PatternKind::Tuple(fields) | PatternKind::Array(fields) => {
            node(
                out,
                if matches!(p.kind, PatternKind::Tuple(_)) {
                    40
                } else {
                    41
                },
                0,
                p.span,
                &[],
                fields.len(),
            );
            for field in fields {
                pattern(out, field);
            }
        }
        PatternKind::Literal { negative, value } => {
            node(out, 51, *negative as u8, p.span, &[], 1);
            expression(
                out,
                &Expr {
                    kind: ExprKind::Literal(value.clone()),
                    span: p.span,
                },
            );
        }
        PatternKind::Variant { path, fields } => match fields {
            PatternFields::Unit => node(out, 46, 0, p.span, path, 0),
            PatternFields::Tuple(items) => {
                node(out, 47, 0, p.span, path, items.len());
                for item in items {
                    pattern(out, item);
                }
            }
            PatternFields::Named(items, rest) => {
                let mut names = path.clone();
                names.extend(items.iter().map(|(name, _)| name.clone()));
                node(out, 48, *rest as u8, p.span, &names, items.len());
                for (_, item) in items {
                    pattern(out, item);
                }
            }
        },
    }
}

fn block(out: &mut Vec<u8>, b: &Block) {
    node(out, 30, 0, b.span, &[], b.statements.len());
    for statement in &b.statements {
        let span = statement.span;
        match &statement.kind {
            StatementKind::Expression(e) => {
                node(out, 31, 0, span, &[], 1);
                expression(out, e);
            }
            StatementKind::Binding {
                mutable,
                pattern: p,
                ty: t,
                value,
            } => {
                node(
                    out,
                    32,
                    *mutable as u8,
                    span,
                    &[],
                    2 + usize::from(t.is_some()),
                );
                pattern(out, p);
                if let Some(t) = t {
                    ty(out, t, 0);
                }
                expression(out, value);
            }
            StatementKind::Return(v) => {
                node(out, 33, 0, span, &[], usize::from(v.is_some()));
                if let Some(e) = v {
                    expression(out, e);
                }
            }
            StatementKind::Break => node(out, 34, 0, span, &[], 0),
            StatementKind::Continue => node(out, 35, 0, span, &[], 0),
            StatementKind::Unsafe(b) => {
                node(out, 36, 0, span, &[], 1);
                block(out, b);
            }
            StatementKind::Promote(e) => {
                node(out, 43, 0, span, &[], 1);
                let ExprKind::Name(name) = &e.kind else {
                    panic!("non-name promotion")
                };
                node(out, 28, 0, e.span, std::slice::from_ref(name), 0);
            }
        }
    }
}

pub(super) fn function(out: &mut Vec<u8>, f: &Function) {
    record(out, 12, &1u64.to_le_bytes());
    callable(out, f, 26, 0, &[]);
}

fn params(out: &mut Vec<u8>, parameters: &[Parameter]) {
    for p in parameters {
        node(
            out,
            27,
            p.mutable as u8 | (p.receiver as u8) << 1,
            p.span,
            &[],
            1 + usize::from(p.ty.is_some()),
        );
        pattern(out, &p.pattern);
        if let Some(t) = &p.ty {
            ty(out, t, 0);
        }
    }
}

fn callable(out: &mut Vec<u8>, f: &Function, tag: u8, flags: u8, names: &[String]) {
    assert!(tag != 53 || f.capture_mutability.is_some());
    let flags = flags
        | ((tag != 53 && f.capture_mutability.is_some()) as u8) << 6
        | (f.c_abi as u8) << 4
        | (f.unsafe_ as u8) << 5
        | f.async_effect as u8
        | (f.capture_mutability.unwrap_or(false) as u8) << 1;
    node(
        out,
        tag,
        flags,
        f.span,
        names,
        f.generics.len() + f.parameters.len() + 1 + usize::from(f.body.is_some()),
    );
    generics_nodes(out, &f.generics);
    params(out, &f.parameters);
    ty(out, &f.result, 0);
    if let Some(body) = &f.body {
        block(out, body);
    }
}

pub(super) fn aggregate(out: &mut Vec<u8>, item: &Item) {
    match &item.kind {
        ItemKind::Interface {
            generics, methods, ..
        } => {
            record(
                out,
                13,
                &((generics.len() + methods.len()) as u64).to_le_bytes(),
            );
            generics_nodes(out, generics);
            for f in methods {
                callable(out, f, 26, 0, std::slice::from_ref(&f.name));
            }
        }
        ItemKind::Aggregate {
            generics,
            interfaces,
            members,
            class,
            ..
        } => {
            let tag = if !class {
                19
            } else if item.attributes.contains(&Attribute::Struct) {
                15
            } else {
                14
            };
            record(
                out,
                tag,
                &((generics.len() + interfaces.len() + members.len()) as u64).to_le_bytes(),
            );
            generics_nodes(out, generics);
            for t in interfaces {
                ty(out, t, 0);
            }
            for m in members {
                match m {
                    Member::Field {
                        name,
                        ty: t,
                        weak,
                        private,
                        span,
                    } => {
                        node(
                            out,
                            54,
                            *private as u8 | (*weak as u8) << 1,
                            *span,
                            std::slice::from_ref(name),
                            1,
                        );
                        ty(out, t, 0);
                    }
                    Member::Const {
                        name,
                        ty: t,
                        value,
                        span,
                    } => {
                        node(out, 55, 0, *span, std::slice::from_ref(name), 2);
                        ty(out, t, 0);
                        expression(out, value);
                    }
                    Member::Method {
                        function: f,
                        private,
                        dispatch,
                    } => {
                        let flags = (*private as u8) << 2
                            | match dispatch {
                                MethodDispatch::Ordinary => 0,
                                MethodDispatch::Inferred => 8,
                                _ => panic!("unsupported dispatch"),
                            };
                        callable(out, f, 26, flags, std::slice::from_ref(&f.name));
                    }
                    Member::Constructor {
                        parameters,
                        body,
                        span,
                    } => {
                        node(out, 52, 0, *span, &[], parameters.len() + 1);
                        params(out, parameters);
                        block(out, body);
                    }
                    Member::Destructor(b) => block(out, b),
                }
            }
        }
        _ => unreachable!(),
    }
}

fn generics_nodes(out: &mut Vec<u8>, generics: &[Generic]) {
    for g in generics {
        let names = std::slice::from_ref(&g.name);
        match &g.kind {
            GenericKind::Type {
                constraints,
                default,
            } => {
                node(
                    out,
                    4,
                    default.is_some() as u8,
                    g.span,
                    names,
                    constraints.len() + usize::from(default.is_some()),
                );
                for value in constraints.iter().chain(default.iter()) {
                    ty(out, value, 0);
                }
            }
            GenericKind::Const { ty: t, default } => {
                node(
                    out,
                    5,
                    default.is_some() as u8,
                    g.span,
                    names,
                    1 + usize::from(default.is_some()),
                );
                ty(out, t, 0);
                if let Some(e) = default {
                    expression(out, e);
                }
            }
        }
    }
}

fn specialize(out: &mut Vec<u8>, span: Span, value: &Expr, args: &[TypeArgument]) {
    node(out, 49, 0, span, &[], args.len() + 1);
    for arg in args {
        match arg {
            TypeArgument::Type(t) => ty(out, t, 0),
            TypeArgument::Const(e) => expression(out, e),
        }
    }
    expression(out, value);
}

pub(super) fn attributes(out: &mut Vec<u8>, attrs: &[Attribute]) {
    for attr in attrs {
        let (tag, names) = match attr {
            Attribute::Copy => (1, &[][..]),
            Attribute::ExplicitCopy => (2, &[][..]),
            Attribute::Eq => (4, &[][..]),
            Attribute::Link(s) => (5, std::slice::from_ref(s)),
            Attribute::ReprC => (6, &[][..]),
            Attribute::Rust(s) => (7, std::slice::from_ref(s)),
            Attribute::Safety(s) => (8, std::slice::from_ref(s)),
            Attribute::Visibility(_) | Attribute::Struct => continue,
        };
        node(
            out,
            57,
            tag,
            Span {
                source: clust_frontend::source::SourceId(0),
                start: 0,
                end: 0,
            },
            names,
            0,
        );
    }
}

pub(super) fn foreign(out: &mut Vec<u8>, tag: u8, functions: &[Function]) {
    record(out, tag, &(functions.len() as u64).to_le_bytes());
    for f in functions {
        assert!(f.c_abi);
        callable(out, f, 26, 0, std::slice::from_ref(&f.name));
    }
}
