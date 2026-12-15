//! Scalar adapters and call-scoped C byte buffers. Ownership stays in Clust.
//! Adapter effects and panics remain calls; reference execution refuses them.
use super::*;
pub(super) struct ForeignDeclarations {
    pub module: a::Module,
    pub imports: BTreeMap<String, h::ForeignImport>,
    pub exports: BTreeMap<String, String>,
}

pub(super) fn prepare(module: &a::Module) -> Result<ForeignDeclarations> {
    let mut module = module.clone();
    module.flatten_extern_blocks();
    let mut imports = BTreeMap::new();
    let mut exports = BTreeMap::new();
    for item in &mut module.items {
        let paths: Vec<_> = item
            .attributes
            .iter()
            .filter_map(|attribute| match attribute {
                a::Attribute::Rust(path) => Some(path.clone()),
                _ => None,
            })
            .collect();
        let is_c = paths.is_empty()
            && matches!(&item.kind, a::ItemKind::Function(function) if function.c_abi);
        if paths.is_empty() && !is_c {
            continue;
        }
        if paths.len() > 1 {
            return Err(error(
                item.span,
                "E0505",
                "a Rust adapter requires exactly one rust attribute",
            ));
        }
        let a::ItemKind::Function(function) = &mut item.kind else {
            return Err(error(
                item.span,
                "E0505",
                "rust attribute requires a single extern function declaration",
            ));
        };
        if is_c && function.name.rsplit("::").next() == Some("main") {
            return Err(error(item.span, "E0505", "main must be a Clust function"));
        }
        if !function.c_abi || (!is_c && function.body.is_some()) || !function.generics.is_empty() {
            return Err(error(
                item.span,
                "E0505",
                "Rust adapters must be nongeneric extern declarations without a body",
            ));
        }
        let safety = item
            .attributes
            .iter()
            .find_map(|attribute| match attribute {
                a::Attribute::Safety(text) => Some(text.clone()),
                _ => None,
            });
        let library = item
            .attributes
            .iter()
            .find_map(|attribute| match attribute {
                a::Attribute::Link(name) => Some(name.clone()),
                _ => None,
            });
        let adapter = h::ForeignImport {
            abi: if is_c {
                h::ForeignAbi::C { library }
            } else {
                h::ForeignAbi::Rust
            },
            path: if is_c {
                function.name.rsplit("::").next().unwrap().to_owned()
            } else {
                paths[0].clone()
            },
            unsafe_: function.unsafe_ || is_c,
            safety,
        };
        if !adapter.valid_path() {
            return Err(error(
                item.span,
                "E0505",
                "Rust adapter path must contain only identifier segments separated by .",
            ));
        }
        for parameter in &function.parameters {
            if is_c
                && function.body.is_none()
                && !parameter.receiver
                && parameter.ty.as_ref().is_some_and(byte_buffer)
            {
                if function.async_effect {
                    return Err(error(
                        parameter.span,
                        "E0505",
                        "C byte buffers require a synchronous call",
                    ));
                }
                continue;
            }
            if parameter.mutable || parameter.receiver {
                return Err(error(
                    parameter.span,
                    "E0505",
                    "scalar Rust adapters take immutable value parameters",
                ));
            }
            scalar_default(
                parameter.ty.as_ref().ok_or_else(|| {
                    error(parameter.span, "E0505", "adapter parameter requires a type")
                })?,
                is_c,
                false,
            )?;
        }
        let result = scalar_default(&function.result, is_c, true)?;
        if is_c && function.body.is_some() {
            if matches!(adapter.abi, h::ForeignAbi::C { library: Some(_) }) || item.private {
                return Err(error(
                    item.span,
                    "E0505",
                    "C exports are public definitions without a link attribute",
                ));
            }
            function.c_abi = false;
            function.unsafe_ = true;
            exports.insert(function.name.clone(), adapter.path);
            continue;
        }
        // This placeholder body supplies a typed result during contract inference.
        // Both reference engines reject adapter entries before reading it;
        // native code generation emits the foreign call instead.
        let mut statements = vec![a::Statement {
            kind: a::StatementKind::Return(Some(result)),
            span: function.span,
        }];
        if is_c {
            statements = vec![a::Statement {
                kind: a::StatementKind::Unsafe(a::Block {
                    statements,
                    span: function.span,
                }),
                span: function.span,
            }];
        }
        function.body = Some(a::Block {
            statements,
            span: function.span,
        });
        function.c_abi = false;
        function.unsafe_ = is_c;
        imports.insert(function.name.clone(), adapter);
    }
    Ok(ForeignDeclarations {
        module,
        imports,
        exports,
    })
}
fn scalar_default(ty: &a::Type, is_c: bool, result: bool) -> Result<a::Expr> {
    let invalid = || error(ty.span, "E0505", "unsupported foreign ABI value type");
    let kind = match &ty.kind {
        a::TypeKind::Tuple(fields) if fields.is_empty() && (!is_c || result) => {
            a::ExprKind::Tuple(vec![])
        }
        a::TypeKind::Pointer { pointee, .. } if is_c => {
            scalar_default(pointee, true, false)?;
            let zero = a::Expr {
                kind: a::ExprKind::Literal(a::Literal::Integer("0".into())),
                span: ty.span,
            };
            let usize_type = a::Type {
                kind: a::TypeKind::Named {
                    path: vec!["usize".into()],
                    arguments: vec![],
                },
                span: ty.span,
            };
            a::ExprKind::Cast {
                value: Box::new(a::Expr {
                    kind: a::ExprKind::Cast {
                        value: Box::new(zero),
                        ty: usize_type,
                    },
                    span: ty.span,
                }),
                ty: ty.clone(),
            }
        }
        a::TypeKind::Named { path, arguments } if path.len() == 1 && arguments.is_empty() => {
            if is_c && matches!(path[0].as_str(), "char" | "str" | "i128" | "u128") {
                return Err(invalid());
            }
            a::ExprKind::Literal(match path[0].as_str() {
                "bool" => a::Literal::Bool(false),
                "char" => a::Literal::Char('\0'),
                "str" => a::Literal::String(String::new()),
                "f32" | "f64" => a::Literal::Float("0.0".into()),
                "i8" | "i16" | "i32" | "i64" | "i128" | "isize" | "u8" | "u16" | "u32" | "u64"
                | "u128" | "usize" => a::Literal::Integer("0".into()),
                _ => return Err(error(
                    ty.span,
                    "E0505",
                    "Rust adapter boundary currently supports only scalar values and static str",
                )),
            })
        }
        _ => {
            return Err(error(
                ty.span,
                "E0505",
                "Rust adapter boundary currently supports only scalar values and static str",
            ))
        }
    };
    Ok(a::Expr {
        kind,
        span: ty.span,
    })
}

fn byte_buffer(ty: &a::Type) -> bool {
    let a::TypeKind::Named { path, arguments } = &ty.kind else {
        return false;
    };
    let [a::TypeArgument::Type(element)] = arguments.as_slice() else {
        return false;
    };
    path == &["$core_vec"]
        && matches!(&element.kind, a::TypeKind::Named { path, arguments } if path == &["u8"] && arguments.is_empty())
}
