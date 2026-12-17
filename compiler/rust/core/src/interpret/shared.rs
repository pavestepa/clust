//! Single-threaded oracle for the same snapshot and conditional commit protocol.
use super::{Integer, TrapKind, Value};

#[derive(Default)]
pub(crate) struct Cells(Vec<Value>);

impl Cells {
    pub(crate) fn apply(
        &mut self,
        op: &str,
        input: Value,
        pair: Option<Value>,
    ) -> Result<Value, TrapKind> {
        if op == "shared_new" {
            let slot = self.0.len();
            self.0.push(input);
            return Ok(Value::Aggregate(vec![Value::Integer(Integer::from_bits(
                clust_semantics::IntegerType::Usize,
                slot as u128,
            ))]));
        }
        let Value::Aggregate(fields) = input else {
            return Err(TrapKind::InvalidIr);
        };
        let [Value::Integer(id)] = fields.as_slice() else {
            return Err(TrapKind::InvalidIr);
        };
        let cell = self
            .0
            .get_mut(id.bits() as usize)
            .ok_or(TrapKind::InvalidIr)?;
        if op == "shared_load" {
            return Ok(cell.clone());
        }
        let Some(Value::Aggregate(pair)) = pair else {
            return Err(TrapKind::InvalidIr);
        };
        let [before, after] = pair.as_slice() else {
            return Err(TrapKind::InvalidIr);
        };
        let success = cell == before;
        if success {
            *cell = after.clone();
        }
        Ok(Value::Bool(success))
    }
}
