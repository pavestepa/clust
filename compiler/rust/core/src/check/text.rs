//! Checked UTF-8 byte primitives used by the owned String library.
use super::*;
impl Checker<'_> {
    pub(super) fn text_builtin(
        &mut self,
        name: &str,
        types: &[a::TypeArgument],
        args: &[a::Expr],
        span: Span,
    ) -> Result<Option<h::Expr>> {
        if !matches!(
            name,
            "str_byte_len" | "str_byte_at" | "write_byte" | "unicode_scalar_or_replacement"
        ) || self.lookup(name).is_some()
            || self.signatures.contains_key(name)
            || self.mono.borrow().templates.contains_key(name)
        {
            return Ok(None);
        }
        if !types.is_empty() || args.len() != if name == "str_byte_at" { 2 } else { 1 } {
            return Err(error(span, "E0313", "invalid text primitive arguments"));
        }
        let parameter = if name == "unicode_scalar_or_replacement" {
            Type::Integer(I::U32)
        } else if name == "write_byte" {
            Type::Integer(I::U8)
        } else {
            Type::Str
        };
        let first = self.expr(&args[0], Some(&parameter), true)?;
        let (kind, ty) = match name {
            "unicode_scalar_or_replacement" => (
                h::ExprKind::Unary("unicode_scalar_or_replacement", Box::new(first)),
                Type::Char,
            ),
            "str_byte_len" => (
                h::ExprKind::Unary("str_byte_len", Box::new(first)),
                Type::Integer(I::Usize),
            ),
            "write_byte" => (
                h::ExprKind::Unary("write_byte", Box::new(first)),
                Type::Unit,
            ),
            _ => {
                let index = self.expr(&args[1], Some(&Type::Integer(I::Usize)), true)?;
                (
                    h::ExprKind::Binary("str_byte_at", Box::new(first), Box::new(index)),
                    Type::Integer(I::U8),
                )
            }
        };
        Ok(Some(h::Expr { kind, ty, span }))
    }
}

impl Checker<'_> {
    pub(super) fn string_method(
        &mut self,
        method: &str,
        receiver: &h::Expr,
        types: &[a::TypeArgument],
        args: &[a::Expr],
        span: Span,
    ) -> Result<Option<h::Expr>> {
        let arity = match method {
            "copy" | "is_empty" | "len" => 0,
            "at" | "byte_at" | "starts_with" | "ends_with" => 1,
            "slice" => 2,
            _ => return Ok(None),
        };
        if !types.is_empty() || args.len() != arity {
            return Err(error(
                span,
                "E0313",
                format!("string.{method} requires {arity} arguments"),
            ));
        }
        if method == "copy" {
            return Ok(Some(receiver.clone()));
        }
        let value = Box::new(receiver.clone());
        let index = Type::Integer(I::Usize);
        let (kind, ty) = match method {
            "len" => (h::ExprKind::Unary("str_byte_len", value), index),
            "at" | "byte_at" => {
                let offset = self.expr(&args[0], Some(&index), true)?;
                (
                    h::ExprKind::Binary("str_byte_at", value, Box::new(offset)),
                    Type::Integer(I::U8),
                )
            }
            "slice" => {
                let start = self.expr(&args[0], Some(&index), true)?;
                let end = self.expr(&args[1], Some(&index), true)?;
                let range = h::Expr {
                    kind: h::ExprKind::Tuple(vec![start, end]),
                    ty: Type::Tuple(vec![index.clone(), index]),
                    span: span.synthetic(30),
                };
                (
                    h::ExprKind::Binary("str_slice", value, Box::new(range)),
                    Type::Str,
                )
            }
            _ => {
                let (op, other) = if method == "is_empty" {
                    (
                        "str_equal",
                        h::Expr {
                            kind: h::ExprKind::Value(Value::Str(String::new())),
                            ty: Type::Str,
                            span: span.synthetic(31),
                        },
                    )
                } else {
                    (
                        if method == "starts_with" {
                            "str_prefix"
                        } else {
                            "str_suffix"
                        },
                        self.expr(&args[0], Some(&Type::Str), true)?,
                    )
                };
                (h::ExprKind::Binary(op, value, Box::new(other)), Type::Bool)
            }
        };
        Ok(Some(h::Expr { kind, ty, span }))
    }
}
