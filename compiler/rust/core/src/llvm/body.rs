use super::*;

pub(super) struct Body<'a> {
    pub(super) f: &'a Function,
    pub(super) functions: &'a [Function],
    pub(super) no_fault: &'a [bool],
    pub(super) effects: &'a [bool],
    pub(super) weak_targets: &'a weak::Targets,
    pub(super) pending: &'a mut Vec<usize>,
    pub(super) owners: &'a [(usize, usize)],
    /// Resource fields of `this` a constructor initializes: field, position
    /// in the layout, drop function, layout and mask slot.
    pub(super) constructed: Vec<(usize, usize, usize, String, usize)>,
    /// Owners with parts that can be moved out, and those parts; the owner's
    /// drop function then reads one flag byte per part from `%moved{id}`.
    pub(super) moved: std::collections::BTreeMap<usize, Vec<Vec<mir::Projection>>>,
    /// Class fields moved out of objects that track field liveness.
    pub(super) moved_fields: Vec<(mir::Place, glue::Mask)>,
    /// The first glue function id; see `glue::Glue::start`.
    pub(super) glue_start: usize,
    pub(super) out: String,
    pub(super) serial: usize,
    pub(super) literals: &'a mut std::collections::BTreeMap<String, usize>,
    pub(super) declarations: &'a mut std::collections::BTreeSet<String>,
}

impl Body<'_> {
    pub(super) fn tmp(&mut self, instruction: String) -> String {
        self.serial += 1;
        let result = format!("%t{}", self.serial);
        writeln!(self.out, "  {result} = {instruction}").unwrap();
        result
    }

    pub(super) fn operand(&mut self, op: &Operand) -> Result<(String, String), String> {
        Ok(match op {
            Operand::Constant(Value::Function(id)) => {
                self.pending.push(*id);
                (
                    "ptr".into(),
                    if self.effects[*id] {
                        format!("@clust.resume{id}")
                    } else {
                        format!("@clust.f{id}")
                    },
                )
            }
            Operand::Constant(Value::Integer(i)) => {
                (format!("i{}", i.ty().bits()), i.bits().to_string())
            }
            Operand::Constant(Value::Str(text)) => {
                let next = self.literals.len();
                let id = self.literals.entry(text.clone()).or_insert(next);
                (
                    "{ ptr, i64 }".into(),
                    format!("{{ ptr @str.{id}, i64 {} }}", text.len()),
                )
            }
            Operand::Constant(Value::Char(c)) => ("i32".into(), u32::from(*c).to_string()),
            Operand::Constant(Value::F32(v)) => (
                "float".into(),
                format!("0x{:016X}", f64::from(*v).to_bits()),
            ),
            Operand::Constant(Value::F64(v)) => {
                ("double".into(), format!("0x{:016X}", v.to_bits()))
            }
            Operand::Constant(Value::Bool(b)) => ("i1".into(), u8::from(*b).to_string()),
            Operand::Constant(Value::Unit) => ("i8".into(), "0".into()),
            Operand::Local(id) => {
                let ty = slot_type(&self.f.locals[*id])?;
                let value = self.tmp(format!("load {ty}, ptr %l{id}"));
                (ty, value)
            }
            _ => return Err("LLVM operand requires non-scalar lowering".into()),
        })
    }

    pub(super) fn place(
        &mut self,
        place: &mir::Place,
        unwind: usize,
    ) -> Result<(String, String), String> {
        let mut ty = self.f.locals[place.local].ty.clone();
        let mut ptr = format!("%l{}", place.local);
        if place.projections.is_empty() && self.f.locals[place.local].view.is_some() {
            return Ok(("ptr".into(), ptr));
        }
        for (depth, projection) in place.projections.iter().enumerate() {
            if depth == 0
                && *projection == mir::Projection::Dereference
                && self.f.locals[place.local].view.is_some()
            {
                ptr = self.tmp(format!("load ptr, ptr {ptr}"));
                continue;
            }
            if *projection == mir::Projection::Dereference {
                if let Type::StoredView(target) = ty {
                    ptr = self.tmp(format!("load ptr, ptr {ptr}"));
                    ty = *target;
                    continue;
                }
            }
            if let mir::Projection::Variant(index) = projection {
                let Type::Enum { variants, .. } = &ty else {
                    return Err("expected LLVM enum layout".into());
                };
                let variant = variants.get(*index).ok_or("invalid LLVM enum variant")?;
                ptr = self.tmp(format!(
                    "getelementptr {}, ptr {ptr}, i32 0, i32 {}",
                    llvm_type(&ty)?,
                    index + 1
                ));
                ty = Type::Tuple(variant.fields.clone());
                continue;
            }
            if let mir::Projection::Field(index) = projection {
                let field = match &ty {
                    Type::Tuple(fields) => fields.get(*index),
                    Type::Record { fields, .. } => fields.get(*index).map(|f| &f.ty),
                    Type::Class { .. } if !string::is_string(&ty) => self
                        .f
                        .classes
                        .get(&ty.class_key())
                        .and_then(|class| class.fields.get(*index))
                        .map(|field| &field.ty),
                    _ => None,
                }
                .ok_or("invalid LLVM aggregate field")?
                .clone();
                let mut layout = llvm_type(&ty)?;
                let mut offset = *index;
                if self.tracked(&ty) {
                    ptr = self.tmp(format!("load ptr, ptr {ptr}"));
                    layout.push_str(".payload");
                    offset += 1;
                }
                ptr = self.tmp(format!(
                    "getelementptr {layout}, ptr {ptr}, i32 0, i32 {offset}"
                ));
                ty = field;
                continue;
            }
            let Type::Array(element, count) = &ty else {
                return Err("unsupported LLVM projection".into());
            };
            let (index_ty, index) = match projection {
                mir::Projection::Index(id) => self.operand(&Operand::Local(*id))?,
                mir::Projection::ConstantIndex(n) => ("i64".into(), n.to_string()),
                _ => return Err("unsupported LLVM array projection".into()),
            };
            if index_ty != "i64" {
                return Err("unsupported LLVM index width".into());
            }
            let valid = self.tmp(format!("icmp ult i64 {index}, {count}"));
            let label = format!("index_ok{}", self.serial);
            writeln!(
                self.out,
                "  br i1 {valid}, label %{label}, label %b{unwind}\n{label}:"
            )
            .unwrap();
            ptr = self.tmp(format!(
                "getelementptr {}, ptr {ptr}, i64 0, i64 {index}",
                llvm_type(&ty)?
            ));
            ty = (**element).clone();
        }
        Ok((llvm_type(&ty)?, ptr))
    }
}
