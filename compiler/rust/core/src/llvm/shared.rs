//! Exchange scalar lanes with the runtime. Never compare struct padding.
use super::*;

pub(super) fn payload(ty: &Type) -> Option<Type> {
    let Type::Record { name, .. } = ty else {
        return None;
    };
    crate::check::shared::payload(name)
}

fn fields(ty: &Type) -> &[Type] {
    match ty {
        Type::Tuple(fields) => fields,
        _ => std::slice::from_ref(ty),
    }
}

pub(super) fn scratch(f: &Function) -> usize {
    f.locals
        .iter()
        .filter_map(|l| payload(&l.ty))
        .map(|ty| fields(&ty).len() * 2)
        .max()
        .unwrap_or(0)
}

impl Body<'_> {
    fn lane(&mut self, i: usize) -> String {
        self.tmp(format!("getelementptr i64, ptr %shared_words, i64 {i}"))
    }

    fn pack(&mut self, ty: &Type, value: &str, offset: usize) -> Result<usize, String> {
        let layout = llvm_type(ty)?;
        for (i, t) in fields(ty).iter().enumerate() {
            let mut word = if matches!(ty, Type::Tuple(_)) {
                self.tmp(format!("extractvalue {layout} {value}, {i}"))
            } else {
                value.to_string()
            };
            let scalar = llvm_type(t)?;
            if scalar != "i64" {
                word = self.tmp(format!("zext {scalar} {word} to i64"));
            }
            let ptr = self.lane(offset + i);
            writeln!(self.out, "  store i64 {word}, ptr {ptr}").unwrap();
        }
        Ok(fields(ty).len())
    }

    pub(super) fn shared_handle(&mut self, operand: &Operand) -> Result<String, String> {
        let (ty, value) = self.operand(operand)?;
        let bits = self.tmp(format!("extractvalue {ty} {value}, 0"));
        Ok(self.tmp(format!("inttoptr i64 {bits} to ptr")))
    }

    pub(super) fn shared_load(&mut self, cell: &Operand, ty: &Type) -> Result<String, String> {
        let ptr = self.shared_handle(cell)?;
        let layout = llvm_type(ty)?;
        let n = fields(ty).len();
        writeln!(
            self.out,
            "  call void @clust_shared_load_v1(ptr {ptr}, ptr %shared_words, i64 {n})"
        )
        .unwrap();
        let mut result = "zeroinitializer".to_string();
        for (i, t) in fields(ty).iter().enumerate() {
            let lane = self.lane(i);
            let mut word = self.tmp(format!("load i64, ptr {lane}"));
            let scalar = llvm_type(t)?;
            if scalar != "i64" {
                word = self.tmp(format!("trunc i64 {word} to {scalar}"));
            }
            result = if matches!(ty, Type::Tuple(_)) {
                self.tmp(format!(
                    "insertvalue {layout} {result}, {scalar} {word}, {i}"
                ))
            } else {
                word
            };
        }
        Ok(result)
    }

    pub(super) fn shared_new(&mut self, value: &Operand, ty: &Type) -> Result<String, String> {
        let (_, v) = self.operand(value)?;
        let n = self.pack(&payload(ty).ok_or("missing shared payload")?, &v, 0)?;
        let ptr = self.tmp(format!(
            "call ptr @clust_shared_new_v1(ptr %shared_words, i64 {n})"
        ));
        let bits = self.tmp(format!("ptrtoint ptr {ptr} to i64"));
        Ok(self.tmp(format!(
            "insertvalue {{ i64 }} zeroinitializer, i64 {bits}, 0"
        )))
    }

    pub(super) fn shared_commit(
        &mut self,
        cell: &Operand,
        pair: &Operand,
    ) -> Result<String, String> {
        let Operand::Local(id) = cell else {
            return Err("shared requires a local handle".into());
        };
        let ty = payload(&self.f.locals[*id].ty).ok_or("invalid shared cell")?;
        let ptr = self.shared_handle(cell)?;
        let (layout, v) = self.operand(pair)?;
        let before = self.tmp(format!("extractvalue {layout} {v}, 0"));
        let after = self.tmp(format!("extractvalue {layout} {v}, 1"));
        let n = self.pack(&ty, &before, 0)?;
        self.pack(&ty, &after, n)?;
        let ok = self.tmp(format!(
            "call i8 @clust_shared_commit_v1(ptr {ptr}, ptr %shared_words, i64 {n})"
        ));
        Ok(self.tmp(format!("icmp ne i8 {ok}, 0")))
    }
}
