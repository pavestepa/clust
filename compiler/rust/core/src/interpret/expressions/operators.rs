use super::*;
impl Engine<'_> {
    pub(super) fn unary(
        &mut self,
        operator: &&'static str,
        value: &Expr,
        frame: &mut Frame,
        span: Span,
    ) -> Result<Value> {
        let value = self.expr(value, frame)?;
        match (*operator, value) {
            (op @ ("shared_load" | "shared_new"), value) => self
                .cells
                .apply(op, value, None)
                .map_err(|kind| trap(kind, span)),
            ("task_join" | "task_cancel" | "task_ready", _) => {
                Err(trap(TrapKind::ForeignFunction, span))
            }
            ("task_yield", Value::Unit) | ("task_sleep", Value::Integer(_)) => Ok(Value::Unit),
            ("tcp_accept", _) => Err(trap(TrapKind::ForeignFunction, span)),
            ("unicode_scalar_or_replacement", Value::Integer(value)) => Ok(Value::Char(
                char::from_u32(value.bits() as u32).unwrap_or(char::REPLACEMENT_CHARACTER),
            )),
            ("str_byte_len", Value::Str(value)) => Ok(Value::Integer(Integer::from_bits(
                clust_semantics::IntegerType::Usize,
                value.len() as u128,
            ))),
            ("write_byte", Value::Integer(value)) => {
                crate::output::write_byte(value.bits() as u8).map_err(|kind| trap(kind, span))
            }
            ("io_print", value) => {
                crate::output::write(value, false).map_err(|kind| trap(kind, span))
            }
            ("io_println", value) => {
                crate::output::write(value, true).map_err(|kind| trap(kind, span))
            }
            ("assert", Value::Bool(true)) => Ok(Value::Unit),
            ("assert", Value::Bool(false)) => Err(trap(TrapKind::Assertion, span)),
            ("raw_read", Value::Pointer(p)) => p.read().map_err(|kind| trap(kind, span)),
            ("-", Value::Integer(value)) => value
                .negate(self.checks)
                .map(Value::Integer)
                .map_err(|e| trap(TrapKind::Arithmetic(e), span)),
            ("!", Value::Integer(value)) => Ok(Value::Integer(value.bit_not())),
            ("!", Value::Bool(value)) => Ok(Value::Bool(!value)),
            ("-", Value::F32(value)) => Ok(Value::F32(-value)),
            ("-", Value::F64(value)) => Ok(Value::F64(-value)),
            _ => Err(trap(TrapKind::InvalidIr, span)),
        }
    }
    pub(super) fn binary_value(
        &mut self,
        operator: &&'static str,
        left: &Expr,
        right: &Expr,
        frame: &mut Frame,
        span: Span,
    ) -> Result<Value> {
        let left = self.expr(left, frame)?;
        if (*operator == "&&" && left == Value::Bool(false))
            || (*operator == "||" && left == Value::Bool(true))
        {
            return Ok(left);
        }
        let right = self.expr(right, frame)?;
        if *operator == "shared_commit" {
            return self
                .cells
                .apply(operator, left, Some(right))
                .map_err(|kind| trap(kind, span));
        }
        if matches!(
            *operator,
            "file_read_block"
                | "file_write_block"
                | "socket_read_block"
                | "socket_write_block"
                | "tcp_listen"
                | "tcp_connect"
                | "task_spawn"
        ) {
            return Err(trap(TrapKind::ForeignFunction, span));
        }
        binary(operator, left, right, self.checks).map_err(|kind| trap(kind, span))
    }
}
