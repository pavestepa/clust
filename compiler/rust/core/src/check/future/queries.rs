use super::*;

impl Checker<'_> {
    // A result forwarded from one argument may be the only later name
    // of a local. Select a retained entry and leave the proof to MIR.
    pub(in super::super) fn forwarded_root(&self, value: &h::Expr, limit: usize) -> Option<usize> {
        match &value.kind {
            h::ExprKind::Local(id) => Some(*id),
            h::ExprKind::View(id) if *id < limit => {
                let [source] = self.storage_sources.get(id)?.as_slice() else {
                    return None;
                };
                self.forwarded_root(source, *id)
            }
            h::ExprKind::ArgumentView { place, .. } | h::ExprKind::Field(place, _) => {
                self.forwarded_root(place, limit)
            }
            h::ExprKind::BorrowedCall { arguments, .. } if arguments.len() == 1 => {
                self.forwarded_root(&arguments[0], limit)
            }
            _ => None,
        }
    }

    pub(in super::super) fn retained_name(&self, source: &a::Expr, value: &h::Expr) -> bool {
        if views::view_root(value) || self.field_view_needed(source) {
            return true;
        }
        let Some(root) = self.forwarded_root(value, self.locals.len()) else {
            return false;
        };
        self.has_observer(root, source.span)
    }

    pub(in super::super) fn has_observer(&self, root: usize, span: Span) -> bool {
        self.scopes
            .iter()
            .flat_map(|scope| scope.values())
            .any(|&id| {
                let alias = &self.locals[id];
                id != root
                    && alias.view.is_some()
                    && self.value_uses.get(&alias.name).is_some_and(|uses| {
                        uses.iter()
                            .any(|s| s.source == span.source && s.start >= span.end)
                    })
                    && self.storage_sources.get(&id).is_some_and(|sources| {
                        sources
                            .iter()
                            .any(|v| self.forwarded_root(v, id) == Some(root))
                    })
            })
    }

    // A loop back edge alone does not keep a binding created inside
    // this iteration alive. The next iteration constructs a new object.
    pub(in super::super) fn field_view_needed(&self, value: &a::Expr) -> bool {
        let Some(place) = as_place(value) else {
            return false;
        };
        if self.loops > 0
            && self.lookup(&place.name).is_some_and(|id| {
                let span = self.locals[id].span;
                self.continuations.last().is_some_and(|(body, _)| {
                    body.span.start <= span.start && span.end <= body.span.end
                })
            })
            && !self.value_uses.get(&place.name).is_some_and(|uses| {
                uses.iter()
                    .any(|s| s.source == value.span.source && s.start >= value.span.end)
            })
        {
            return false;
        }
        self.call_view_needed(value)
    }

    pub(in super::super) fn call_view_needed(&self, value: &a::Expr) -> bool {
        if self.ownership_view_needed(value) {
            return true;
        }
        let Some(target) = as_place(value) else {
            return false;
        };
        // Arguments can be followed by more reads in the same expression,
        // unlike a binding's complete initializer. Keep this suffix conservative.
        self.continuations.last().is_some_and(|(body, index)| {
            let end = body.statements[*index].span.end;
            self.value_uses.get(&target.name).is_some_and(|uses| {
                uses.iter().any(|s| {
                    s.source == value.span.source && s.start >= value.span.end && s.start < end
                })
            })
        })
    }
}

impl Checker<'_> {
    pub(in super::super) fn ownership_view_needed(&self, value: &a::Expr) -> bool {
        let Some(target) = as_place(value) else {
            return false;
        };
        if self
            .lookup(&target.name)
            .is_some_and(|id| self.locals[id].view.is_some())
        {
            return true;
        }
        let mut flow = Flow {
            live: true,
            used: false,
            stopped: false,
        };
        for (depth, (body, index)) in self.continuations.iter().rev().enumerate() {
            // Reach the enclosing expression only after the inner continuation.
            // A definite replacement in that continuation kills the old value,
            // including before the next iteration of an enclosing loop.
            if depth > 0 && flow.live && !flow.stopped {
                let end = body.statements[*index].span.end;
                if self.value_uses.get(&target.name).is_some_and(|uses| {
                    uses.iter().any(|s| {
                        s.source == value.span.source && s.start >= value.span.end && s.start < end
                    })
                }) {
                    return true;
                }
            }
            // A return's value never continues into later statements in this
            // block or its enclosing blocks. Uses on those paths must not turn
            // a returned owner into a view of a dying parameter.
            if matches!(body.statements[*index].kind, a::StatementKind::Return(_)) {
                break;
            }
            flow.statements(&body.statements[index + 1..], &target);
        }
        flow.used || self.loops > 0 && flow.live && !flow.stopped
    }
}
