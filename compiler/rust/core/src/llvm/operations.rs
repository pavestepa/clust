use super::*;

#[derive(Clone, Copy)]
pub(super) enum Hint {
    Plain,
    WriteBack(crate::puro::regions::WriteBack),
    Column(usize, usize),
    Reader {
        caller: usize,
        call: usize,
        argument: usize,
        slot: usize,
    },
    Inline,
}

impl Body<'_> {
    pub(super) fn operation(
        &mut self,
        op: &Operation,
        checks: OverflowChecks,
        ty: &str,
        unwind: usize,
        destination: &mir::Place,
    ) -> Result<String, String> {
        self.planned_operation(op, checks, ty, unwind, destination, Hint::Plain)
    }

    pub(super) fn planned_operation(
        &mut self,
        op: &Operation,
        checks: OverflowChecks,
        ty: &str,
        unwind: usize,
        destination: &mir::Place,
        hint: Hint,
    ) -> Result<String, String> {
        match op {
            Operation::Identity(left, right) => {
                let tracked =
                    mir::verify::place_type(self.f, left).is_some_and(|ty| self.tracked(&ty));
                let (_, mut left) = self.place(left, unwind)?;
                let (_, mut right) = self.place(right, unwind)?;
                if tracked {
                    left = self.tmp(format!("load ptr, ptr {left}"));
                    right = self.tmp(format!("load ptr, ptr {right}"));
                }
                Ok(self.tmp(format!("icmp eq ptr {left}, {right}")))
            }
            Operation::Unary("weak_identity", Operand::Address(place)) => {
                let (_, slot) = self.place(place, unwind)?;
                let object = self.tmp(format!("load ptr, ptr {slot}"));
                Ok(self.tmp(format!(
                    "call {{ i64, i64 }} @clust.weak.token(ptr {object})"
                )))
            }
            Operation::Unary("task_ready", Operand::Address(task)) => {
                let (_, ptr) = self.place(task, unwind)?;
                let task = self.tmp(format!("load ptr, ptr {ptr}"));
                let ready = self.tmp(format!("call i32 @clust_task_ready_v1(ptr {task})"));
                Ok(self.tmp(format!("icmp ne i32 {ready}, 0")))
            }
            Operation::Unary("weak_alive", token) => {
                let (_, token) = self.operand(token)?;
                let object = self.tmp(format!(
                    "call ptr @clust.weak.lookup({{ i64, i64 }} {token})"
                ));
                Ok(self.tmp(format!("icmp ne ptr {object}, null")))
            }
            Operation::Binary("weak_access", token, callback) => {
                self.weak_access(token, callback, ty, unwind)
            }
            Operation::AllocateClass(_) if self.tracked(&self.f.locals[destination.local].ty) => {
                let size = self.tmp(format!(
                    "ptrtoint ptr getelementptr ({ty}.payload, ptr null, i64 1) to i64"
                ));
                let object = self.tmp(format!("call ptr @calloc(i64 1, i64 {size})"));
                let null = self.tmp(format!("icmp eq ptr {object}, null"));
                writeln!(
                    self.out,
                    "  br i1 {null}, label %b{unwind}, label %allocated{}\nallocated{}:",
                    self.serial, self.serial
                )
                .unwrap();
                Ok(self.tmp(format!("insertvalue {ty} zeroinitializer, ptr {object}, 0")))
            }
            Operation::AllocateClass(_) => Ok("zeroinitializer".into()),
            Operation::CompleteClass(value) => {
                let (_, v) = self.operand(value)?;
                if self.tracked(&self.f.locals[destination.local].ty) {
                    let object = self.tmp(format!("extractvalue {ty} {v}, 0"));
                    let phase = self.tmp(format!(
                        "getelementptr %weak.header, ptr {object}, i32 0, i32 2"
                    ));
                    writeln!(self.out, "  store i8 1, ptr {phase}").unwrap();
                }
                Ok(v)
            }
            Operation::Borrow(p) | Operation::CapturePlace(p) | Operation::StoreView(p) => {
                Ok(self.place(p, unwind)?.1)
            }
            Operation::Unary("shared_new", v) => {
                self.shared_new(v, &self.f.locals[destination.local].ty)
            }
            Operation::Unary("shared_load", v) => {
                self.shared_load(v, &self.f.locals[destination.local].ty)
            }
            Operation::Binary("shared_commit", cell, pair) => self.shared_commit(cell, pair),
            Operation::Copy(p)
                if shared::payload(&self.f.locals[destination.local].ty).is_some() =>
            {
                let (ty, ptr) = self.place(p, unwind)?;
                let value = self.tmp(format!("load {ty}, ptr {ptr}"));
                let bits = self.tmp(format!("extractvalue {ty} {value}, 0"));
                let cell = self.tmp(format!("inttoptr i64 {bits} to ptr"));
                writeln!(self.out, "  call void @clust_shared_retain_v1(ptr {cell})").unwrap();
                Ok(value)
            }
            Operation::Use(a) => Ok(self.operand(a)?.1),
            Operation::LoadView(p) | Operation::Copy(p) | Operation::Move(p) => {
                let (ty, ptr) = self.place(p, unwind)?;
                let value = self.tmp(format!("load {ty}, ptr {ptr}"));
                if let (Operation::Move(_), [mir::Projection::Index(local)]) =
                    (op, p.projections.as_slice())
                {
                    if self.moved.contains_key(&p.local) {
                        let (_, index) = self.operand(&Operand::Local(*local))?;
                        let flag = self.tmp(format!(
                            "getelementptr i8, ptr %moved{}, i64 {index}",
                            p.local
                        ));
                        writeln!(self.out, "  store i8 1, ptr {flag}").unwrap();
                    }
                }
                Ok(value)
            }
            Operation::Tag(value) => {
                let (ty, v) = self.operand(value)?;
                Ok(self.tmp(format!("extractvalue {ty} {v}, 0")))
            }
            Operation::TagPlace(place) => {
                let (_, ptr) = self.place(place, unwind)?;
                Ok(self.tmp(format!("load i32, ptr {ptr}")))
            }
            Operation::Enum(index, fields) => {
                let mut result =
                    self.tmp(format!("insertvalue {ty} zeroinitializer, i32 {index}, 0"));
                for (field, value) in fields.iter().enumerate() {
                    let (t, v) = self.operand(value)?;
                    result = self.tmp(format!(
                        "insertvalue {ty} {result}, {t} {v}, {}, {field}",
                        index + 1
                    ));
                }
                Ok(result)
            }
            Operation::Aggregate(elements) => {
                let mut values = Vec::with_capacity(elements.len());
                for element in elements {
                    values.push(self.operand(element)?);
                }
                // Constant elements form one constant; only the others need
                // an `insertvalue` each.
                let constant = |value: &str| !value.contains('%');
                let (open, close) = if ty.starts_with('[') {
                    ("[", "]")
                } else if ty.starts_with("{") {
                    ("{ ", " }")
                } else {
                    ("", "")
                };
                let folded = !open.is_empty() && values.iter().any(|(_, v)| constant(v));
                let mut aggregate = if folded {
                    let fields: Vec<_> = values
                        .iter()
                        .map(|(t, v)| {
                            if constant(v) {
                                format!("{t} {v}")
                            } else {
                                format!("{t} poison")
                            }
                        })
                        .collect();
                    format!("{open}{}{close}", fields.join(", "))
                } else {
                    "zeroinitializer".to_owned()
                };
                for (index, (element_ty, value)) in values.iter().enumerate() {
                    if folded && constant(value) {
                        continue;
                    }
                    aggregate = self.tmp(format!(
                        "insertvalue {ty} {aggregate}, {element_ty} {value}, {index}"
                    ));
                }
                Ok(aggregate)
            }
            Operation::Unary(name @ ("io_print" | "io_println"), value) => {
                self.print(value, *name == "io_println", unwind)
            }
            Operation::Unary("assert", value) => {
                let (_, v) = self.operand(value)?;
                self.serial += 1;
                writeln!(
                    self.out,
                    "  br i1 {v}, label %assert_ok{}, label %b{unwind}\nassert_ok{}:",
                    self.serial, self.serial
                )
                .unwrap();
                Ok("0".into())
            }
            Operation::Unary("-", value) => {
                let (ty, v) = self.operand(value)?;
                if matches!(ty.as_str(), "float" | "double") {
                    return Ok(self.tmp(format!("fneg {ty} {v}")));
                }
                if checks == OverflowChecks::Checked {
                    let width: u32 = ty
                        .trim_start_matches('i')
                        .parse()
                        .map_err(|_| "invalid negation width")?;
                    let failed = self.tmp(format!("icmp eq {ty} {v}, {}", 1u128 << (width - 1)));
                    writeln!(
                        self.out,
                        "  br i1 {failed}, label %b{unwind}, label %neg_ok{}\nneg_ok{}:",
                        self.serial, self.serial
                    )
                    .unwrap();
                }
                Ok(self.tmp(format!("sub {ty} 0, {v}")))
            }
            Operation::Unary("!" | "~", value) => {
                let (ty, v) = self.operand(value)?;
                Ok(self.tmp(format!("xor {ty} {v}, -1")))
            }
            Operation::Unary("write_byte", value) => {
                let (_, byte) = self.operand(value)?;
                self.declarations.insert("declare i32 @putchar(i32)".into());
                let arg = self.tmp(format!("zext i8 {byte} to i32"));
                let result = self.tmp(format!("call i32 @putchar(i32 {arg})"));
                let failed = self.tmp(format!("icmp slt i32 {result}, 0"));
                let label = format!("write_ok{}", self.serial);
                writeln!(
                    self.out,
                    "  br i1 {failed}, label %b{unwind}, label %{label}\n{label}:"
                )
                .unwrap();
                Ok("0".into())
            }
            Operation::Unary("unicode_scalar_or_replacement", value) => {
                let (_, scalar) = self.operand(value)?;
                let high = self.tmp(format!("icmp ugt i32 {scalar}, 1114111"));
                let offset = self.tmp(format!("sub i32 {scalar}, 55296"));
                let surrogate = self.tmp(format!("icmp ult i32 {offset}, 2048"));
                let invalid = self.tmp(format!("or i1 {high}, {surrogate}"));
                Ok(self.tmp(format!("select i1 {invalid}, i32 65533, i32 {scalar}")))
            }
            Operation::Unary("str_byte_len", value) => {
                let (ty, value) = self.operand(value)?;
                Ok(self.tmp(format!("extractvalue {ty} {value}, 1")))
            }
            Operation::Binary("assert_disjoint", a, b) => {
                let (ty, a) = self.operand(a)?;
                let (_, b) = self.operand(b)?;
                let distinct = self.tmp(format!("icmp ne {ty} {a}, {b}"));
                self.serial += 1;
                writeln!(
                    self.out,
                    "  br i1 {distinct}, label %disjoint_ok{}, label %b{unwind}\ndisjoint_ok{}:",
                    self.serial, self.serial
                )
                .unwrap();
                Ok("0".into())
            }
            Operation::Binary("str_join", a, b) => {
                self.declarations
                    .insert("declare ptr @clust_text_join_v1(ptr,i64,ptr,i64)".into());
                let (ty, a) = self.operand(a)?;
                let (_, b) = self.operand(b)?;
                let x = self.tmp(format!("extractvalue {ty} {a}, 0"));
                let n = self.tmp(format!("extractvalue {ty} {a}, 1"));
                let y = self.tmp(format!("extractvalue {ty} {b}, 0"));
                let m = self.tmp(format!("extractvalue {ty} {b}, 1"));
                let data = self.tmp(format!(
                    "call ptr @clust_text_join_v1(ptr {x}, i64 {n}, ptr {y}, i64 {m})"
                ));
                let failed = self.tmp(format!("icmp eq ptr {data}, null"));
                let label = format!("join_ok{}", self.serial);
                writeln!(
                    self.out,
                    "  br i1 {failed}, label %b{unwind}, label %{label}\n{label}:"
                )
                .unwrap();
                let len = self.tmp(format!("add i64 {n}, {m}"));
                let desc = self.tmp(format!("insertvalue {ty} zeroinitializer, ptr {data}, 0"));
                Ok(self.tmp(format!("insertvalue {ty} {desc}, i64 {len}, 1")))
            }
            Operation::Binary("str_slice", text, range) => {
                self.declarations
                    .insert(include_str!("string_boundary.ll").into());
                let (ty, text) = self.operand(text)?;
                let (rt, range) = self.operand(range)?;
                let data = self.tmp(format!("extractvalue {ty} {text}, 0"));
                let length = self.tmp(format!("extractvalue {ty} {text}, 1"));
                let start = self.tmp(format!("extractvalue {rt} {range}, 0"));
                let end = self.tmp(format!("extractvalue {rt} {range}, 1"));
                let a = self.tmp(format!(
                    "call i1 @clust.str.boundary(ptr {data}, i64 {length}, i64 {start})"
                ));
                let b = self.tmp(format!(
                    "call i1 @clust.str.boundary(ptr {data}, i64 {length}, i64 {end})"
                ));
                let both = self.tmp(format!("and i1 {a}, {b}"));
                let ordered = self.tmp(format!("icmp ule i64 {start}, {end}"));
                let valid = self.tmp(format!("and i1 {both}, {ordered}"));
                let label = format!("slice_ok{}", self.serial);
                writeln!(
                    self.out,
                    "  br i1 {valid}, label %{label}, label %b{unwind}\n{label}:"
                )
                .unwrap();
                let ptr = self.tmp(format!("getelementptr i8, ptr {data}, i64 {start}"));
                let bytes = self.tmp(format!("sub i64 {end}, {start}"));
                let result = self.tmp(format!("insertvalue {ty} zeroinitializer, ptr {ptr}, 0"));
                Ok(self.tmp(format!("insertvalue {ty} {result}, i64 {bytes}, 1")))
            }
            Operation::Binary(op @ ("str_equal" | "str_prefix" | "str_suffix"), a, b) => {
                let (ty, a) = self.operand(a)?;
                let (_, b) = self.operand(b)?;
                let len_a = self.tmp(format!("extractvalue {ty} {a}, 1"));
                let len_b = self.tmp(format!("extractvalue {ty} {b}, 1"));
                let predicate = if *op == "str_equal" { "eq" } else { "uge" };
                let same = self.tmp(format!("icmp {predicate} i64 {len_a}, {len_b}"));
                let count = self.tmp(format!("select i1 {same}, i64 {len_b}, i64 0"));
                let mut data_a = self.tmp(format!("extractvalue {ty} {a}, 0"));
                if *op == "str_suffix" {
                    let offset = self.tmp(format!("sub i64 {len_a}, {count}"));
                    data_a = self.tmp(format!("getelementptr i8, ptr {data_a}, i64 {offset}"));
                }
                let data_b = self.tmp(format!("extractvalue {ty} {b}, 0"));
                self.declarations
                    .insert("declare i32 @memcmp(ptr, ptr, i64)".into());
                let cmp = self.tmp(format!(
                    "call i32 @memcmp(ptr {data_a}, ptr {data_b}, i64 {count})"
                ));
                let equal = self.tmp(format!("icmp eq i32 {cmp}, 0"));
                Ok(self.tmp(format!("and i1 {same}, {equal}")))
            }
            Operation::Binary("str_byte_at", text, index) => {
                let (ty, text) = self.operand(text)?;
                let (_, index) = self.operand(index)?;
                let length = self.tmp(format!("extractvalue {ty} {text}, 1"));
                let valid = self.tmp(format!("icmp ult i64 {index}, {length}"));
                let label = format!("byte_ok{}", self.serial);
                writeln!(
                    self.out,
                    "  br i1 {valid}, label %{label}, label %b{unwind}\n{label}:"
                )
                .unwrap();
                let data = self.tmp(format!("extractvalue {ty} {text}, 0"));
                let ptr = self.tmp(format!("getelementptr i8, ptr {data}, i64 {index}"));
                Ok(self.tmp(format!("load i8, ptr {ptr}")))
            }
            Operation::Binary(operator, a, b) => {
                let (lhs_ty, lhs) = self.operand(a)?;
                if matches!(lhs_ty.as_str(), "float" | "double") {
                    let (_, rhs) = self.operand(b)?;
                    let opcode = match *operator {
                        "+" => "fadd",
                        "-" => "fsub",
                        "*" => "fmul",
                        "/" => "fdiv",
                        "%" => "frem",
                        "==" => "fcmp oeq",
                        "!=" => "fcmp une",
                        "<" => "fcmp olt",
                        "<=" => "fcmp ole",
                        ">" => "fcmp ogt",
                        ">=" => "fcmp oge",
                        _ => return Err("unsupported LLVM floating-point operation".into()),
                    };
                    return Ok(self.tmp(format!("{opcode} {lhs_ty} {lhs}, {rhs}")));
                }
                if !lhs_ty.starts_with('i') {
                    return Err("unsupported LLVM aggregate binary operation".into());
                }
                let (rhs_ty, rhs) = self.operand(b)?;
                let signed = match a {
                    Operand::Local(id) => {
                        matches!(&self.f.locals[*id].ty, Type::Integer(t) if t.is_signed())
                    }
                    Operand::Constant(Value::Integer(i)) => i.ty().is_signed(),
                    _ => false,
                };
                let opcode = match *operator {
                    "+" | "-" | "*" if checks == OverflowChecks::Checked => {
                        let operation = match *operator {
                            "+" => "add",
                            "-" => "sub",
                            _ => "mul",
                        };
                        let prefix = if signed { "s" } else { "u" };
                        let name = format!("@llvm.{prefix}{operation}.with.overflow.{lhs_ty}");
                        let pair = format!("{{ {lhs_ty}, i1 }}");
                        self.declarations
                            .insert(format!("declare {pair} {name}({lhs_ty}, {lhs_ty})"));
                        let tuple = self.tmp(format!(
                            "call {pair} {name}({lhs_ty} {lhs}, {lhs_ty} {rhs})"
                        ));
                        let failed = self.tmp(format!("extractvalue {pair} {tuple}, 1"));
                        let ok = format!("arith_ok{}", self.serial);
                        writeln!(
                            self.out,
                            "  br i1 {failed}, label %b{unwind}, label %{ok}\n{ok}:"
                        )
                        .unwrap();
                        return Ok(self.tmp(format!("extractvalue {pair} {tuple}, 0")));
                    }
                    "<<" | ">>" => {
                        let width: u32 = lhs_ty[1..].parse().map_err(|_| "invalid shift width")?;
                        let count_width: u32 = rhs_ty[1..]
                            .parse()
                            .map_err(|_| "invalid shift count width")?;
                        if checks == OverflowChecks::Checked {
                            let invalid = self.tmp(format!("icmp uge {rhs_ty} {rhs}, {width}"));
                            writeln!(self.out,"  br i1 {invalid}, label %b{unwind}, label %shift_ok{}\nshift_ok{}:",self.serial,self.serial).unwrap();
                        }
                        let count = self.tmp(format!("and {rhs_ty} {rhs}, {}", width - 1));
                        let count = match count_width.cmp(&width) {
                            std::cmp::Ordering::Less => {
                                self.tmp(format!("zext {rhs_ty} {count} to {lhs_ty}"))
                            }
                            std::cmp::Ordering::Greater => {
                                self.tmp(format!("trunc {rhs_ty} {count} to {lhs_ty}"))
                            }
                            std::cmp::Ordering::Equal => count,
                        };
                        let opcode = if *operator == "<<" {
                            "shl"
                        } else if signed {
                            "ashr"
                        } else {
                            "lshr"
                        };
                        return Ok(self.tmp(format!("{opcode} {lhs_ty} {lhs}, {count}")));
                    }
                    "/" | "%" => {
                        let zero = self.tmp(format!("icmp eq {lhs_ty} {rhs}, 0"));
                        let invalid = if signed {
                            let width: u32 =
                                lhs_ty[1..].parse().map_err(|_| "invalid division width")?;
                            let min = 1u128 << (width - 1);
                            let is_min = self.tmp(format!("icmp eq {lhs_ty} {lhs}, {min}"));
                            let neg_one = self.tmp(format!("icmp eq {lhs_ty} {rhs}, -1"));
                            let overflow = self.tmp(format!("and i1 {is_min}, {neg_one}"));
                            self.tmp(format!("or i1 {zero}, {overflow}"))
                        } else {
                            zero
                        };
                        let label = format!("div_ok{}", self.serial);
                        writeln!(
                            self.out,
                            "  br i1 {invalid}, label %b{unwind}, label %{label}\n{label}:"
                        )
                        .unwrap();
                        match (*operator, signed) {
                            ("/", true) => "sdiv",
                            ("/", false) => "udiv",
                            (_, true) => "srem",
                            _ => "urem",
                        }
                    }
                    "&" => "and",
                    "|" => "or",
                    "^" => "xor",
                    "+" => "add",
                    "-" => "sub",
                    "*" => "mul",
                    "<" => {
                        if signed {
                            "icmp slt"
                        } else {
                            "icmp ult"
                        }
                    }
                    "<=" => {
                        if signed {
                            "icmp sle"
                        } else {
                            "icmp ule"
                        }
                    }
                    ">" => {
                        if signed {
                            "icmp sgt"
                        } else {
                            "icmp ugt"
                        }
                    }
                    ">=" => {
                        if signed {
                            "icmp sge"
                        } else {
                            "icmp uge"
                        }
                    }
                    "==" => "icmp eq",
                    "!=" => "icmp ne",
                    _ => return Err(format!("LLVM binary operation {operator} is unsupported")),
                };
                Ok(self.tmp(format!("{opcode} {lhs_ty} {lhs}, {rhs}")))
            }
            Operation::Cast(a, Type::Integer(target)) => {
                let source = match a {
                    Operand::Local(id) => match self.f.locals[*id].ty {
                        Type::Integer(t) => t,
                        Type::Char => clust_semantics::IntegerType::U32,
                        _ => return Err("unsupported LLVM cast source".into()),
                    },
                    Operand::Constant(Value::Integer(i)) => i.ty(),
                    Operand::Constant(Value::Char(_)) => clust_semantics::IntegerType::U32,
                    _ => return Err("unsupported LLVM cast operand".into()),
                };
                let (from, value) = self.operand(a)?;
                if source.bits() == target.bits() {
                    return Ok(value);
                }
                let opcode = if source.bits() > target.bits() {
                    "trunc"
                } else if source.is_signed() {
                    "sext"
                } else {
                    "zext"
                };
                Ok(self.tmp(format!("{opcode} {from} {value} to {ty}")))
            }
            Operation::Call(..)
            | Operation::CallView { .. }
            | Operation::CallStorage { .. }
            | Operation::CallIndirect(..) => {
                let (target, ops, parameters) = match op {
                    Operation::Call(id, ops)
                    | Operation::CallStorage {
                        function: id,
                        arguments: ops,
                        ..
                    }
                    | Operation::CallView {
                        function: id,
                        arguments: ops,
                        ..
                    } => {
                        let name = match hint {
                            Hint::Plain | Hint::Inline | Hint::WriteBack(_) => {
                                format!("@clust.f{id}")
                            }
                            Hint::Column(mask, _) => {
                                format!("@clust.f{id}{}", vector::suffix(mask))
                            }
                            Hint::Reader { caller, call, .. } => {
                                format!("@clust.f{id}.packed{caller}.{call}")
                            }
                        };
                        (name, ops, Some(&self.functions[*id]))
                    }
                    Operation::CallIndirect(callee, ops, _) => (self.operand(callee)?.1, ops, None),
                    _ => unreachable!(),
                };
                let mut args = vec!["ptr %fault".to_owned()];
                for (index, op) in ops.iter().enumerate() {
                    if let Hint::Reader { argument, slot, .. } = hint {
                        if index == argument {
                            let base = self.tmp(format!("load ptr, ptr %puro.base{slot}"));
                            args.push(format!("ptr {base}"));
                            continue;
                        }
                    }
                    // Must match the callee's parameter list in `emit_module`.
                    let reference = match parameters {
                        Some(callee) => callee
                            .parameters
                            .get(index)
                            .and_then(|p| super::parameter_by_reference(&callee.locals[*p]))
                            .is_some(),
                        None => matches!(op, Operand::Local(id)
                            if super::parameter_by_reference(&self.f.locals[*id]).is_some()),
                    };
                    let (t, v) = if let Operand::Address(place) = op {
                        ("ptr".into(), self.place(place, unwind)?.1)
                    } else if reference {
                        let Operand::Local(id) = op else {
                            return Err("large read-only argument needs a temporary".into());
                        };
                        if self.f.locals[*id].view.is_some() {
                            return Err("large read-only argument needs an owned temporary".into());
                        }
                        ("ptr".into(), format!("%l{id}"))
                    } else {
                        self.operand(op)?
                    };
                    args.push(format!("{t} {v}"));
                }
                if let Hint::Column(_, initial) = hint {
                    if parameters.is_some_and(|callee| callee.name.starts_with("$core_vec.push$")) {
                        args.push(format!("i64 {initial}"));
                    }
                }
                self.forget_consumed(op);
                let suffix = if matches!(hint, Hint::Inline) {
                    " alwaysinline"
                } else {
                    ""
                };
                let result = self.tmp(format!("call {ty} {target}({}){suffix}", args.join(", ")));
                if let Hint::WriteBack(update) = hint {
                    vector::scatter(self, update)?;
                }
                if matches!(op, Operation::Call(id, _) if self.no_fault[*id]) {
                    return Ok(result);
                }
                let failed = self.tmp("load i1, ptr %fault".into());
                let ok = format!("call_ok{}", self.serial);
                writeln!(
                    self.out,
                    "  br i1 {failed}, label %b{unwind}, label %{ok}\n{ok}:"
                )
                .unwrap();
                Ok(result)
            }
            _ => Err(format!("unsupported LLVM operation {op:?}")),
        }
    }
}
