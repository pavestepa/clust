use super::*;
impl Engine<'_> {
    pub(super) fn invoke(&mut self, expr: &Expr, frame: &mut Frame, span: Span) -> Result<Value> {
        let (id, arguments) = match &expr.kind {
            ExprKind::Call(id, arguments) => (*id, arguments),
            ExprKind::StorageCall {
                function,
                arguments,
                ..
            }
            | ExprKind::BorrowedCall {
                function,
                arguments,
                ..
            } => (*function, arguments),
            ExprKind::New {
                constructor,
                arguments,
            } => (*constructor, arguments),
            ExprKind::CallIndirect(callee, arguments, _) => {
                let Value::Function(id) = self.expr(callee, frame)? else {
                    return Err(trap(TrapKind::InvalidIr, span));
                };
                (id, arguments)
            }
            _ => unreachable!(),
        };
        let mut args = Vec::new();
        for (index, value) in arguments.iter().enumerate() {
            let argument = match &value.kind {
                ExprKind::ArgumentView { place, .. } => self
                    .place(place, frame)
                    .and_then(|p| p.captured().map_err(|kind| trap(kind, span)))
                    .map(Argument::Borrowed),
                _ => self.expr(value, frame).map(Argument::Owned),
            };
            match argument {
                Ok(argument) => args.push(argument),
                Err(signal) => {
                    if matches!(&signal,Signal::Trap(t) if t.kind==TrapKind::DoublePanic) {
                        return Err(signal);
                    }
                    let mut pending = match &signal {
                        Signal::Trap(t) => Some(t.clone()),
                        _ => None,
                    };
                    for (argument, expression) in args.into_iter().zip(&arguments[..index]).rev() {
                        if let Argument::Owned(value) = argument {
                            self.drop_value(value, &expression.ty, &mut pending, span)
                                .map_err(Signal::Trap)?;
                        }
                    }
                    return Err(pending.map(Signal::Trap).unwrap_or(signal));
                }
            }
        }
        self.disjoint(id, arguments, &args, frame, span)?;
        let object = if matches!(&expr.kind, ExprKind::New { .. }) {
            let name = &expr.ty.class_key();
            let object =
                memory::allocate_class(name, &self.program.classes[name], self.clock.clone());
            args.insert(
                0,
                Argument::Borrowed(memory::class_reference(object.clone(), self.clock.clone())),
            );
            Some(object)
        } else {
            None
        };
        // A small `var` value parameter is copied in and written back only
        // after a successful return, matching the native lowering. A call
        // through a function value passes the place itself.
        let write_back = if matches!(&expr.kind, ExprKind::CallIndirect(..)) {
            Vec::new()
        } else {
            self.copy_in(id, &mut args, span)?
        };
        let result = self.call(id, args, span);
        if result.is_ok() {
            for (place, copy) in write_back {
                let value = copy.read().map_err(|kind| trap(kind, span))?;
                place.write(value).map_err(|kind| trap(kind, span))?;
            }
        }
        let Some(object) = object else {
            return result;
        };
        match result {
            Ok(_) => {
                let value = Value::Class(object);
                memory::complete_class(&value).map_err(|kind| trap(kind, span))?;
                Ok(value)
            }
            Err(Signal::Trap(error)) => {
                if error.kind == TrapKind::DoublePanic {
                    return Err(Signal::Trap(error));
                }
                let mut pending = Some(error);
                self.drop_value(Value::Class(object), &expr.ty, &mut pending, span)
                    .map_err(Signal::Trap)?;
                Err(Signal::Trap(pending.unwrap()))
            }
            Err(signal) => Err(signal),
        }
    }

    /// Two arguments of one call may select the same array element only when
    /// neither is a `var` parameter; the checker accepted the call on that
    /// condition (`mir::disjoint`).
    fn disjoint(
        &mut self,
        id: FunctionId,
        expressions: &[Expr],
        args: &[Argument],
        frame: &mut Frame,
        span: Span,
    ) -> Result<()> {
        let function = &self.program.functions[id];
        let mut places = Vec::new();
        for (index, (argument, expression)) in args.iter().zip(expressions).enumerate() {
            let mutable = function.parameters.get(index).is_some_and(|p| {
                function.locals[*p].view == Some(crate::mir::loans::Access::Mutable)
            });
            match argument {
                Argument::Borrowed(place) => places.push((place.clone(), mutable)),
                // A copied array element; its index expressions are plain.
                Argument::Owned(_) if pure_element(expression) => {
                    places.push((self.place(expression, frame)?, false))
                }
                Argument::Owned(_) => {}
            }
        }
        for (n, (a, a_mutable)) in places.iter().enumerate() {
            for (b, b_mutable) in &places[n + 1..] {
                if (*a_mutable || *b_mutable) && a.overlaps(b) {
                    return Err(trap(TrapKind::Assertion, span));
                }
            }
        }
        Ok(())
    }

    fn copy_in(
        &mut self,
        id: FunctionId,
        args: &mut [Argument],
        span: Span,
    ) -> Result<Vec<(Place, Place)>> {
        let mut write_back = Vec::new();
        let function = &self.program.functions[id];
        for (argument, parameter) in args.iter_mut().zip(&function.parameters) {
            let local = &function.locals[*parameter];
            if local.view != Some(crate::mir::loans::Access::Mutable)
                || !crate::mir::copy_in_out::small(&local.ty)
            {
                continue;
            }
            let Argument::Borrowed(place) = argument else {
                continue;
            };
            let value = place.read().map_err(|kind| trap(kind, span))?;
            let copy = Place {
                slot: memory::typed_slot(local.ty.clone(), self.clock.clone()),
                projections: vec![],
            };
            copy.write(value).map_err(|kind| trap(kind, span))?;
            write_back.push((place.clone(), copy.clone()));
            *argument = Argument::Borrowed(copy);
        }
        Ok(write_back)
    }
}

/// An array element whose place can be evaluated again without effects.
fn pure_element(expression: &Expr) -> bool {
    fn pure(expression: &Expr) -> bool {
        match &expression.kind {
            ExprKind::Local(_) | ExprKind::Value(_) => true,
            ExprKind::Field(base, _) => pure(base),
            ExprKind::Index(base, index) => pure(base) && pure(index),
            _ => false,
        }
    }
    matches!(&expression.kind, ExprKind::Index(..)) && pure(expression)
}
