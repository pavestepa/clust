use super::*;
use std::collections::BTreeMap;

/// Identity-observed classes have a stable native payload. Other classes
/// retain their inline representation.
pub(super) type Targets = BTreeMap<String, usize>;

pub(super) fn targets(program: &mir::Program) -> Targets {
    let mut targets = Targets::new();
    for f in &program.functions {
        for b in &f.blocks {
            if let Terminator::Evaluate {
                operation: Operation::Unary("weak_identity", Operand::Address(p)),
                ..
            } = &b.terminator
            {
                if let Some(ty @ Type::Class { .. }) = mir::verify::place_type(f, p) {
                    let id = program.functions.len() + targets.len();
                    targets.entry(ty.class_key()).or_insert(id);
                }
            }
        }
    }
    targets
}

pub(super) fn destructor(id: usize, user: Option<usize>, fields: Option<usize>) -> String {
    let mut ir = format!("define internal i8 @clust.f{id}(ptr %fault, ptr %self) {{\n  %object = load ptr, ptr %self\n  %phasep = getelementptr %weak.header, ptr %object, i32 0, i32 2\n  %phase = load i8, ptr %phasep\n  store i8 2, ptr %phasep\n  call void @clust.weak.unlink(ptr %object)\n");
    if let Some(drop) = user {
        writeln!(ir,"  %ready = icmp eq i8 %phase, 1\n  br i1 %ready, label %drop, label %release\ndrop:\n  call i8 @clust.f{drop}(ptr %fault, ptr %self)\n  br label %release\nrelease:").unwrap();
    }
    if let Some(fields) = fields {
        writeln!(ir, "  call i8 @clust.f{fields}(ptr %fault, ptr %object)").unwrap();
    }
    ir.push_str("  %kindp = getelementptr %weak.header, ptr %object, i32 0, i32 3\n  %kind = load i8, ptr %kindp\n  %owned = icmp eq i8 %kind, 0\n  br i1 %owned, label %deallocate, label %done\ndeallocate:\n  call void @free(ptr %object)\n  br label %done\ndone:\n  ret i8 0\n}\n");
    ir
}

impl Body<'_> {
    pub(super) fn tracked(&self, ty: &Type) -> bool {
        matches!(ty, Type::Class { .. }) && self.weak_targets.contains_key(&ty.class_key())
    }

    pub(super) fn weak_access(
        &mut self,
        token: &Operand,
        callback: &Operand,
        result: &str,
        unwind: usize,
    ) -> Result<String, String> {
        let Operand::Local(id) = callback else {
            return Err("expected checked weak callback".into());
        };
        let Type::Function {
            result: scalar,
            parameters,
            ..
        } = &self.f.locals[*id].ty
        else {
            return Err("invalid weak callback".into());
        };
        if !self.tracked(&parameters[0].1) {
            return Err("weak access requires a matching native class layout".into());
        }
        let scalar = llvm_type(scalar)?;
        let (_, token) = self.operand(token)?;
        let (_, callback) = self.operand(callback)?;
        let object = self.tmp(format!(
            "call ptr @clust.weak.lookup({{ i64, i64 }} {token})"
        ));
        let live = self.tmp(format!("icmp ne ptr {object}, null"));
        let n = self.serial;
        writeln!(self.out,"  br i1 {live}, label %access{n}, label %expired{n}\naccess{n}:\n  store ptr {object}, ptr %weak_receiver").unwrap();
        let value = self.tmp(format!(
            "call {scalar} {callback}(ptr %fault, ptr %weak_receiver)"
        ));
        let failed = self.tmp("load i1, ptr %fault".into());
        writeln!(
            self.out,
            "  br i1 {failed}, label %b{unwind}, label %some{n}\nsome{n}:"
        )
        .unwrap();
        let tag = self.tmp(format!("insertvalue {result} zeroinitializer, i32 1, 0"));
        let some = self.tmp(format!(
            "insertvalue {result} {tag}, {scalar} {value}, 2, 0"
        ));
        writeln!(
            self.out,
            "  br label %option{n}\nexpired{n}:\n  br label %option{n}\noption{n}:"
        )
        .unwrap();
        Ok(self.tmp(format!(
            "phi {result} [{some}, %some{n}], [zeroinitializer, %expired{n}]"
        )))
    }
}
