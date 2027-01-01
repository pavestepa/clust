use super::*;

impl Checker<'_> {
    pub(super) fn require_raw_unsafe(&self, span: Span) -> Result<()> {
        if self.unsafe_depth == 0 {
            Err(error(
                span,
                "E0500",
                "raw operation requires an explicit unsafe block (unsafe* { ... })",
            ))
        } else {
            Ok(())
        }
    }
}

impl Checker<'_> {
    // Rewrite only the source path, before materializing any runtime arguments.
    pub(super) fn indexed_write(&mut self, place: &a::Expr) -> Result<Option<a::Expr>> {
        let span = place.span;
        match &place.kind {
            a::ExprKind::Index { value, index }
                if matches!(self.expr(value, None, true)?.ty,
                Type::Class { ref name, .. } if self.nominals.origin(name) == "$core_vec") =>
            {
                let callee = a::Expr {
                    kind: a::ExprKind::Member {
                        value: value.clone(),
                        name: "$index_write".into(),
                    },
                    span,
                };
                Ok(Some(a::Expr {
                    kind: a::ExprKind::Call {
                        callee: Box::new(callee),
                        types: vec![],
                        arguments: vec![(**index).clone()],
                    },
                    span,
                }))
            }
            a::ExprKind::Member { value, name } => {
                Ok(self.indexed_write(value)?.map(|base| a::Expr {
                    kind: a::ExprKind::Member {
                        value: Box::new(base),
                        name: name.clone(),
                    },
                    span,
                }))
            }
            _ => Ok(None),
        }
    }

    pub(super) fn writable_local(&self, id: usize) -> bool {
        self.locals[id].mutable || self.promotions.iter().any(|scope| scope.contains(&id))
    }

    pub(super) fn mutable_place(&self, place: &h::Expr) -> Result<()> {
        if self.pending_result_place(place) {
            return Ok(());
        }
        match &place.kind {
            h::ExprKind::Unary("storage_view_mut", _) => Ok(()),
            h::ExprKind::Local(id) if self.writable_local(*id) => Ok(()),
            h::ExprKind::View(id)
                if self.locals[*id].view == Some(crate::mir::loans::Access::Mutable) =>
            {
                Ok(())
            }
            h::ExprKind::CallIndirect(
                _,
                _,
                h::CallContract {
                    view: Some(contract),
                    ..
                },
            )
            | h::ExprKind::BorrowedCall { contract, .. }
                if contract.access == crate::mir::loans::Access::Mutable =>
            {
                Ok(())
            }
            // A class field can retain another local. The holder must be
            // writable here. COLI checks the actual target at the use site.
            h::ExprKind::StoredView(field)
                if matches!(place.ty, Type::Class { copy: false, .. })
                    && matches!(&field.kind, h::ExprKind::Field(base,_) if matches!(base.ty, Type::Class {..})) =>
            {
                self.mutable_place(field)
            }
            h::ExprKind::Index(base, _)
            | h::ExprKind::Field(base, _)
            | h::ExprKind::Payload(base, _) => self.mutable_place(base),
            _ => {
                let mut diagnostic =
                    error(place.span, "E0317", "assignment requires a mutable place");
                if let h::ExprKind::View(id) = place.kind {
                    diagnostic = diagnostic.with_note(
                        self.locals[id].span,
                        "this binding only grants readonly access",
                    );
                } else if matches!(place.kind, h::ExprKind::BorrowedCall { .. }) {
                    diagnostic =
                        diagnostic.with_note(place.span, "this call returns a readonly borrow");
                }
                Err(diagnostic)
            }
        }
    }
}
