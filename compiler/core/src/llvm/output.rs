//! Scalar output through the host C stream. Text is length-delimited.
use super::*;

impl Body<'_> {
    fn output_checked(&mut self, result: &str, unwind: usize) {
        let failed = self.tmp(format!("icmp slt i32 {result}, 0"));
        writeln!(
            self.out,
            "  br i1 {failed}, label %b{unwind}, label %output_ok{}\noutput_ok{}:",
            self.serial, self.serial
        )
        .unwrap();
    }

    pub(super) fn print(
        &mut self,
        op: &Operand,
        newline: bool,
        unwind: usize,
    ) -> Result<String, String> {
        let (ty, value) = self.operand(op)?;
        let integer = match op {
            Operand::Local(id) => match &self.f.locals[*id].ty {
                Type::Integer(i) => Some(*i),
                _ => None,
            },
            Operand::Constant(Value::Integer(i)) => Some(i.ty()),
            _ => None,
        };
        self.declarations.insert("declare i32 @putchar(i32)".into());
        if let Some(i) = integer {
            if i.bits() > 64 {
                return Err("wide integer output needs decimal conversion".into());
            }
            let arg = if i.bits() == 64 {
                value
            } else {
                let extend = if i.is_signed() { "sext" } else { "zext" };
                self.tmp(format!("{extend} {ty} {value} to i64"))
            };
            let format = if i.is_signed() { "%lld\0" } else { "%llu\0" };
            let (_, fmt) = self.operand(&Operand::Constant(Value::Str(format.into())))?;
            let ptr = self.tmp(format!("extractvalue {{ ptr, i64 }} {fmt}, 0"));
            self.declarations
                .insert("declare i32 @printf(ptr, ...)".into());
            let result = self.tmp(format!("call i32 (ptr, ...) @printf(ptr {ptr}, i64 {arg})"));
            self.output_checked(&result, unwind);
        } else {
            let text = match ty.as_str() {
                "{ ptr, i64 }"
                    if matches!(op, Operand::Constant(Value::Str(_)))
                        || matches!(op,Operand::Local(id) if self.f.locals[*id].ty==Type::Str) =>
                {
                    value
                }
                "i1" => {
                    let slice = "{ ptr, i64 }";
                    let (_, yes) = self.operand(&Operand::Constant(Value::Str("true".into())))?;
                    let (_, no) = self.operand(&Operand::Constant(Value::Str("false".into())))?;
                    self.tmp(format!("select i1 {value}, {slice} {yes}, {slice} {no}"))
                }
                _ => return Err("unsupported scalar output type".into()),
            };
            let ptr = self.tmp(format!("extractvalue {{ ptr, i64 }} {text}, 0"));
            let len = self.tmp(format!("extractvalue {{ ptr, i64 }} {text}, 1"));
            let n = self.serial;
            writeln!(self.out,"  br label %start{n}\nstart{n}:\n  br label %print{n}\nprint{n}:\n  %index{n} = phi i64 [0, %start{n}], [%next{n}, %advance{n}]").unwrap();
            let done = self.tmp(format!("icmp eq i64 %index{n}, {len}"));
            writeln!(
                self.out,
                "  br i1 {done}, label %printed{n}, label %byte{n}\nbyte{n}:"
            )
            .unwrap();
            let address = self.tmp(format!("getelementptr i8, ptr {ptr}, i64 %index{n}"));
            let byte = self.tmp(format!("load i8, ptr {address}"));
            let arg = self.tmp(format!("zext i8 {byte} to i32"));
            let r = self.tmp(format!("call i32 @putchar(i32 {arg})"));
            self.output_checked(&r, unwind);
            writeln!(self.out,"  br label %advance{n}\nadvance{n}:\n  %next{n} = add i64 %index{n}, 1\n  br label %print{n}\nprinted{n}:").unwrap();
        }
        if newline {
            let r = self.tmp("call i32 @putchar(i32 10)".into());
            self.output_checked(&r, unwind);
        }
        Ok("0".into())
    }
}
