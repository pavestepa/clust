use super::*;

impl Parser {
    /// An omitted async unit result and a fixed-array result both start with
    /// `{`. A named function or lambda has another body delimiter after an
    /// array type; do not consume the actual body on a failed speculation.
    pub(super) fn async_array_result(&mut self, signature: bool) -> Option<Type> {
        self.try_async_array_result(|parser| parser.at("{") || (signature && parser.at(";")))
    }

    fn try_async_array_result(&mut self, follows_type: impl FnOnce(&Self) -> bool) -> Option<Type> {
        if !self.at("{") {
            return None;
        }
        let (position, last, edits) = (self.pos, self.last, self.edits.len());
        if let Ok(ty) = self.ty() {
            self.lines();
            if follows_type(self) {
                return Some(ty);
            }
        }
        for (index, token) in self.edits.drain(edits..).rev() {
            self.tokens[index] = token;
        }
        self.pos = position;
        self.last = last;
        None
    }
    fn mutable_callable_type(&self) -> bool {
        if !self.word("var") {
            return false;
        }
        let tokens = &self.tokens[self.pos + 1..];
        if tokens
            .first()
            .is_none_or(|token| token.kind != TokenKind::Symbol("("))
        {
            return false;
        }
        let mut depth = 0;
        for (index, token) in tokens.iter().enumerate() {
            match token.kind {
                TokenKind::Symbol("(") => depth += 1,
                TokenKind::Symbol(")") => {
                    depth -= 1;
                    if depth == 0 {
                        return tokens[index + 1..]
                            .iter()
                            .find(|token| token.kind != TokenKind::Newline)
                            .is_some_and(|token| token.kind == TokenKind::Symbol("=>"));
                    }
                }
                TokenKind::Eof => return false,
                _ => {}
            }
        }
        false
    }

    pub(super) fn ty(&mut self) -> Result<Type> {
        self.nested(|p| p.type_inner())
    }

    fn type_inner(&mut self) -> Result<Type> {
        self.unsupported()?;
        let start = self.current().span;
        let kind = if self.eat("!") {
            TypeKind::Named {
                path: vec!["$never".into()],
                arguments: vec![],
            }
        } else if self.eat_word("weak") {
            let target = self.ty()?;
            TypeKind::Named {
                path: vec!["$core_weak".into()],
                arguments: vec![TypeArgument::Type(target)],
            }
        } else if self.word("extern") {
            return Err(self.error("C callback types require the native Clust compiler"));
        } else if self.eat_word("unsafe") {
            let mut ty = self.ty()?;
            let TypeKind::Function { unsafe_, .. } = &mut ty.kind else {
                return Err(self.error("unsafe type requires a function signature"));
            };
            *unsafe_ = true;
            ty.span = start.join(self.last);
            return Ok(ty);
        } else if self.mutable_callable_type() {
            self.bump();
            let mut ty = self.ty()?;
            let TypeKind::Function {
                mutable_receiver, ..
            } = &mut ty.kind
            else {
                return Err(self.error("var type requires a callable signature or pointer"));
            };
            *mutable_receiver = true;
            ty.span = start.join(self.last);
            return Ok(ty);
        } else if self.at("*") || self.word("var") {
            if !self.internal {
                return Err(self.error("raw pointers require the native Clust compiler and are unsupported by the Rust frontend"));
            }
            let mutable = self.eat_word("var");
            self.expect("*")?;
            self.lines();
            TypeKind::Pointer {
                mutable,
                pointee: Box::new(self.ty()?),
            }
        } else if self.eat("{") {
            self.lines();
            let element = Box::new(self.ty()?);
            self.expect(";")?;
            self.lines();
            let length = Box::new(self.expr(0, true, false)?);
            self.lines();
            self.expect("}")?;
            TypeKind::Array { element, length }
        } else if self.eat("(") {
            self.lines();
            let mut parameters = Vec::new();
            let mut comma = false;
            while !self.at(")") {
                let pointer_type = self
                    .tokens
                    .get(self.pos + 1)
                    .is_some_and(|token| token.kind == TokenKind::Symbol("*"));
                let mutable =
                    !pointer_type && !self.mutable_callable_type() && self.eat_word("var");
                let ty = self.ty()?;
                parameters.push((mutable, ty));
                self.lines();
                if !self.eat(",") {
                    break;
                }
                comma = true;
                self.lines();
            }
            self.expect(")")?;
            if self.eat("=>") {
                self.lines();
                let async_effect = self.eat_word("async");
                if async_effect {
                    self.lines();
                }
                let array_result = if async_effect {
                    self.try_async_array_result(|parser| {
                        ["{", ")", ",", ";", "=", ">", ">>", ">=", ">>="]
                            .iter()
                            .any(|token| parser.at(token))
                    })
                } else {
                    None
                };
                let result = if let Some(result) = array_result {
                    result
                } else if async_effect
                    && [")", ",", ";", "=", "{", "}", ">", ">>", ">=", ">>="]
                        .iter()
                        .any(|token| self.at(token))
                {
                    Type {
                        kind: TypeKind::Tuple(vec![]),
                        span: self.last,
                    }
                } else {
                    self.ty()?
                };
                TypeKind::Function {
                    unsafe_: false,
                    async_effect,
                    mutable_receiver: false,
                    parameters,
                    result: Box::new(result),
                }
            } else {
                if parameters.iter().any(|(mutable, _)| *mutable) {
                    return Err(self.error("var in a type requires a function parameter"));
                }
                if parameters.len() == 1 && !comma {
                    let mut ty = parameters.pop().unwrap().1;
                    ty.span = start.join(self.last);
                    return Ok(ty);
                }
                TypeKind::Tuple(parameters.into_iter().map(|(_, ty)| ty).collect())
            }
        } else {
            let mut path = vec![self.path_segment()?];
            while self.eat(".") {
                path.push(self.path_segment()?);
            }
            let primitive = path.len() == 1
                && [
                    "i8", "i16", "i32", "i64", "i128", "isize", "u8", "u16", "u32", "u64", "u128",
                    "usize", "f32", "f64", "bool", "char", "str", "string",
                ]
                .contains(&path[0].as_str());
            let arguments = if self.at("<") && !primitive {
                self.type_arguments()?
            } else {
                Vec::new()
            };
            TypeKind::Named { path, arguments }
        };
        Ok(Type {
            kind,
            span: start.join(self.last),
        })
    }

    pub(super) fn close_angle(&mut self) -> Result<()> {
        if self.eat(">") {
            return Ok(());
        }
        if self.at(">>") || self.at(">=") || self.at(">>=") {
            let span = self.current().span;
            self.last = Span {
                end: span.start + 1,
                ..span
            };
            self.edits.push((self.pos, self.tokens[self.pos].clone()));
            let remaining = match self.current().kind {
                TokenKind::Symbol(">>") => ">",
                TokenKind::Symbol(">=") => "=",
                _ => ">=",
            };
            self.tokens[self.pos] = Token {
                kind: TokenKind::Symbol(remaining),
                span: Span {
                    start: span.start + 1,
                    ..span
                },
            };
            Ok(())
        } else {
            Err(self.error("expected '>'"))
        }
    }
}

mod arguments;
