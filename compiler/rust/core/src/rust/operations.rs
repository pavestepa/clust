use super::*;
impl Emitter {
    pub(super) fn operation(&self, op: &Operation, target: &Type, f: &Function) -> String {
        let operand = |v: &Operand| match v {
            Operand::Address(p) => self.view(p, f),
            _ => self.operand(v),
        };
        match op {
            Operation::Spawn(..) => unreachable!("spawn requires continuation lowering"),
            Operation::StorageView { arguments, .. } => {
                let Operand::Address(storage) = &arguments[0] else {
                    unreachable!()
                };
                let data = self.place(storage, f).0;
                let index = operand(&arguments[1]);
                if !self.resource(target) {
                    return format!("{{let storage={data};let index={index};if index>=(*storage).f1 {{return Err(fault);}}(*storage).f0.add(index)}}");
                }
                let id = self.type_id(target);
                format!("{{let storage={data};let index={index};if index>=(*storage).f1 {{return Err(fault);}}V{id} {{data:(*storage).f0.add(index).read()}}}}")
            }
            Operation::Unary("weak_identity", value) => {
                let object = operand(value);
                let id = self.type_id(&self.operand_ty(value, f));
                let result =
                    self.aggregate(&["address".into(), "generation as usize".into()], target);
                format!("{{let object={object};let address=identity{id}(object.data);let target_type=identity_type{id}(object.data);let generation=if identity_live{id}(object.data)==0 {{0}} else if let Some((id,_))=ctx.weak.get(&address) {{*id}} else {{let id=ctx.stamp();ctx.weak.insert(address,(id,target_type));id}};{result}}}")
            }
            Operation::Unary("task_ready", Operand::Address(task)) => {
                let (ptr, _) = self.place(task, f);
                format!("(*{ptr}).is_finished()")
            }
            Operation::Unary("weak_alive", value) => {
                let token = operand(value);
                format!("{{let token={token};ctx.weak.get(&token.f0).is_some_and(|(id,_)|*id==token.f1 as u64)}}")
            }
            Operation::Binary("weak_access", token, callback) => {
                let token = operand(token);
                let callback_value = operand(callback);
                let Type::Function { parameters, .. } = self.operand_ty(callback, f) else {
                    unreachable!()
                };
                let expected = &parameters[0].1;
                let id = self.type_id(expected);
                let some = self.enum_value(1, &["result".into()], target);
                let none = self.enum_value(0, &[], target);
                let mut branches=format!("{id}=>{{let result=callback(ctx,V{id} {{data:token.f0 as *mut H{id}}})?;{some}}},");
                if matches!(expected,Type::Class {name,..} if name.starts_with("$poly$")) {
                    let fields = &self.classes[&expected.class_key()].fields;
                    let cases = &fields[0].ty;
                    let Type::Enum { variants, .. } = cases else {
                        unreachable!()
                    };
                    for (variant, payload) in variants.iter().enumerate() {
                        let actual = &payload.fields[0];
                        if !matches!(actual,Type::Class {name,..} if !name.starts_with("$poly$")) {
                            continue;
                        }
                        let child = self.type_id(actual);
                        let case = self.enum_value(
                            variant,
                            &[format!("token.f0 as *mut H{child}")],
                            cases,
                        );
                        let payload_type = self.class_payload(&expected.class_key());
                        let payload = self.aggregate(&[case], &payload_type);
                        let state = self.type_id(&payload_type);
                        branches.push_str(&format!("{child}=>{{let mut wrapper=empty{id}();wrapper.data.write({payload});wrapper.state=S{state}::LIVE;wrapper.complete=true;let address=std::ptr::addr_of_mut!(wrapper);let result=callback(ctx,V{id} {{data:address}});ctx.weak.remove(&(address as usize));let result=result?;{some}}},"));
                    }
                }
                format!("{{let token={token};let callback={callback_value};if let Some((generation,kind))=ctx.weak.get(&token.f0).copied() {{if generation==token.f1 as u64 {{match kind {{{branches}_=>{none}}}}} else {{{none}}}}} else {{{none}}}}}")
            }
            Operation::StoreView(p) => self.view(p, f),
            Operation::LoadView(p) => format!("({}).read()", self.place(p, f).0),
            Operation::Identity(a, b) => {
                let (left, left_type) = self.place(a, f);
                let (right, right_type) = self.place(b, f);
                format!(
                    "identity{}(({left}).read())==identity{}(({right}).read())",
                    self.type_id(&left_type),
                    self.type_id(&right_type)
                )
            }
            Operation::AllocateClass(_) => format!("new{}()", self.type_id(target)),
            Operation::CompleteClass(value) => {
                format!("{{let heap={};(*heap).complete=true;heap}}", operand(value))
            }
            Operation::CapturePlace(p) if matches!(target, Type::Class { .. }) => {
                let (data, _) = self.place(p, f);
                let (state, stamp) = self.state_place(p, f);
                format!(
                    "W{} {{data:{data},state:{state},stamp:{stamp}}}",
                    self.type_id(target)
                )
            }
            Operation::Borrow(p) | Operation::CapturePlace(p) => self.view(p, f),
            Operation::Copy(p) => self.copy_expression(&self.place(p, f).0, target),
            Operation::Move(p) => format!("({}).read()", self.place(p, f).0),
            Operation::Use(Operand::Constant(v)) => self.typed_constant(v, target),
            Operation::Use(v) => operand(v),
            Operation::Cast(v, ty) => format!("({} as {})", operand(v), self.ty(ty)),
            Operation::Unary("storage_detach", value) => {
                let value = operand(value);
                let result = self.aggregate(&["a.f0".into(), "a.f1".into()], target);
                format!("{{let a={value};{result}}}")
            }
            Operation::Unary("raw_expose" | "raw_expose_mut" | "raw_recover", value) => {
                format!("({} as {})", operand(value), self.ty(target))
            }
            Operation::Unary("storage_allocate", count) => {
                let Type::Pointer { pointee, .. } = target else {
                    unreachable!()
                };
                let ty = self.ty(pointee);
                let count = operand(count);
                format!("{{let count={count};let layout=std::alloc::Layout::array::<{ty}>(count).map_err(|_|fault)?;if layout.size()==0 {{std::ptr::NonNull::<{ty}>::dangling().as_ptr()}} else {{let p=std::alloc::alloc(layout).cast::<{ty}>();if p.is_null() {{return Err(fault);}}p}}}}")
            }
            Operation::Unary(
                op @ ("raw_initialize"
                | "storage_initialize"
                | "storage_replace"
                | "storage_take"
                | "raw_take"
                | "raw_drop"
                | "storage_drop"
                | "storage_drop_range"
                | "storage_adopt"
                | "storage_release"
                | "storage_check_range"
                | "storage_move_slots"
                | "storage_address"
                | "storage_address_mut"),
                args,
            ) => {
                let Type::Tuple(fields) = self.operand_ty(args, f) else {
                    unreachable!()
                };
                let Type::Pointer { pointee, .. } = &fields[0] else {
                    unreachable!()
                };
                let args = operand(args);
                let ty = self.ty(pointee);
                let body=match *op {
                    "storage_address"=>"if a.f2>a.f1 {return Err(fault);}a.f0.add(a.f2) as *const _".into(),
                    "storage_address_mut"=>"if a.f2>a.f1 {return Err(fault);}a.f0.add(a.f2)".into(),
                    "storage_move_slots"=>"if a.f2>a.f1 || a.f6>a.f1-a.f2 || a.f5>a.f4 || a.f6>a.f4-a.f5 {return Err(fault);}std::ptr::copy(a.f3.add(a.f5),a.f0.add(a.f2),a.f6)".into(),
                    "storage_check_range"=>"if a.f2>a.f1 || a.f3>a.f1-a.f2 {return Err(fault);}".into(),
                    "raw_initialize" | "storage_initialize"=>"a.f0.add(a.f1).write(a.f2)".into(),
                    "storage_replace"=>"a.f0.add(a.f1).replace(a.f2)".into(),
                    "raw_take" | "storage_take"=>"a.f0.add(a.f1).read()".into(),
                    "storage_drop_range"=> {
                        let bounds="if a.f2>a.f1 || a.f3>a.f1-a.f2 {return Err(fault);}";
                        if self.resource(pointee) {
                            let id=self.type_id(pointee);
                            format!("{bounds}let mut pending=None;for index in a.f2..a.f2+a.f3 {{let mut state=S{id}::LIVE;if let Err(e)=drop{id}(ctx,a.f0.add(index),&mut state,fault) {{if pending.is_none() {{pending=Some(e);}}}}}}if let Some(e)=pending {{return Err(e);}}")
                        } else {bounds.into()}
                    },
                    "raw_drop" | "storage_drop"=>if self.resource(pointee) {
                        let id=self.type_id(pointee);
                        format!("let mut state=S{id}::LIVE;drop{id}(ctx,a.f0.add(a.f1),&mut state,fault)?")
                    } else {"()".into()},
                    "storage_adopt"=>format!("let _=std::alloc::Layout::array::<{ty}>(a.f1).map_err(|_|fault)?;if a.f0.is_null() || (a.f0 as usize)%std::mem::align_of::<{ty}>()!=0 {{return Err(fault);}}"),
                    "storage_release"=>format!("let layout=std::alloc::Layout::array::<{ty}>(a.f1).map_err(|_|fault)?;if layout.size()!=0 {{std::alloc::dealloc(a.f0.cast(),layout);}}"),
                    _=>unreachable!(),
                };
                format!("{{let a={args};{body}}}")
            }
            Operation::Unary("raw_addr" | "raw_addr_mut", Operand::Address(p)) => {
                format!("({} as {})", self.place(p, f).0, self.ty(target))
            }
            Operation::Unary("raw_read", p) => format!("({}).read()", operand(p)),
            Operation::Binary("raw_write", p, v) => {
                format!("({}).write({})", operand(p), operand(v))
            }
            Operation::Binary("assert_disjoint", a, b) => {
                format!(
                    "{{if {}=={} {{eprintln!(\"two arguments of one call select the same array element\");return Err(fault);}}}}",
                    operand(a),
                    operand(b)
                )
            }
            Operation::Binary("checked_index", index, length) => {
                format!(
                    "{{let index={};if index>={} {{return Err(fault);}}index}}",
                    operand(index),
                    operand(length)
                )
            }
            Operation::Binary("raw_difference", a, b) => {
                format!("({}).offset_from({})", operand(a), operand(b))
            }
            Operation::Binary(op @ ("raw_offset_sub" | "raw_offset"), p, n) => {
                let Type::Pointer { pointee, .. } = target else {
                    unreachable!()
                };
                let pointer = operand(p);
                let amount = operand(n);
                let offset = if *op == "raw_offset_sub" {
                    "n.checked_neg().ok_or(fault)?"
                } else {
                    "n"
                };
                let zero = if crate::layout::layout(pointee).is_ok_and(|l| l.size() == 0) {
                    "if n!=0 {return Err(fault);}"
                } else {
                    ""
                };
                format!("{{let p={pointer};let n={amount};{zero}p.offset({offset})}}")
            }
            Operation::Unary("shared_new", v) => {
                let id = self.type_id(target);
                let value = operand(v);
                let storage = match self.operand_ty(v, f) {
                    Type::Tuple(fields) => format!(
                        "std::sync::Mutex::new({})",
                        shared_words("value", fields.len())
                    ),
                    _ => "std::sync::atomic::AtomicU64::new(value as u64)".into(),
                };
                format!("{{let value={value};T{id}(std::sync::Arc::new({storage}))}}")
            }
            Operation::Unary("shared_load", v) => {
                let ty = self.ty(target);
                let Operand::Local(id) = v else {
                    unreachable!()
                };
                let slot = format!("(*l{id}).0");
                if let Type::Tuple(fields) = target {
                    let init = fields
                        .iter()
                        .enumerate()
                        .map(|(i, t)| {
                            if *t == Type::Bool {
                                format!("f{i}:row[{i}]!=0,")
                            } else {
                                format!("f{i}:row[{i}] as {},", self.ty(t))
                            }
                        })
                        .collect::<String>();
                    format!("{{let row=*{slot}.lock().unwrap();{ty}{{{init}}}}}")
                } else if *target == Type::Bool {
                    format!("{slot}.load(std::sync::atomic::Ordering::Acquire)!=0")
                } else {
                    format!("{slot}.load(std::sync::atomic::Ordering::Acquire) as {ty}")
                }
            }
            Operation::Binary("shared_commit", cell, pair) => {
                let Operand::Local(id) = cell else {
                    unreachable!()
                };
                let slot = format!("(*l{id}).0");
                let Type::Tuple(types) = self.operand_ty(pair, f) else {
                    unreachable!()
                };
                let update = if let Type::Tuple(fields) = &types[0] {
                    let before = shared_words("pair.f0", fields.len());
                    let after = shared_words("pair.f1", fields.len());
                    format!("let mut row={slot}.lock().unwrap();if *row=={before}{{*row={after};true}}else{{false}}")
                } else {
                    format!("{slot}.compare_exchange(pair.f0 as u64,pair.f1 as u64,std::sync::atomic::Ordering::AcqRel,std::sync::atomic::Ordering::Acquire).is_ok()")
                };
                format!("{{let pair={};{update}}}", operand(pair))
            }
            Operation::Unary(op, v) => {
                let value = operand(v);
                if *op == "unicode_scalar_or_replacement" {
                    format!("char::from_u32({value}).unwrap_or(char::REPLACEMENT_CHARACTER)")
                } else if *op == "str_byte_len" {
                    format!("({value}).len()")
                } else if *op == "write_byte" {
                    format!("{{use std::io::Write;std::io::stdout().lock().write_all(&[{value}]).map_err(|_|fault)?;}}")
                } else if *op == "io_print" || *op == "io_println" {
                    let format = if *op == "io_println" { "{}\n" } else { "{}" };
                    format!("{{use std::io::Write;write!(std::io::stdout().lock(),{format:?},{value}).map_err(|_|fault)?;}}")
                } else if *op == "assert" {
                    format!("{{if !({value}) {{return Err(fault);}}}}")
                } else if *op == "-" && matches!(target, Type::Integer(_)) {
                    if self.checks == OverflowChecks::Checked {
                        format!("({value}).checked_neg().ok_or(fault)?")
                    } else {
                        format!("({value}).wrapping_neg()")
                    }
                } else if *op == "~" {
                    format!("!({value})")
                } else {
                    format!("{op}({value})")
                }
            }
            Operation::Binary(op, a, b) => {
                let left = operand(a);
                let right = operand(b);
                if *op == "str_join" {
                    return format!("{{let a={left};let b={right};let data=join_text(a,b).ok_or(fault)?;std::str::from_utf8_unchecked(std::slice::from_raw_parts(data,a.len()+b.len()))}}");
                }
                if *op == "str_prefix" {
                    return format!("({left}).starts_with({right})");
                }
                if *op == "str_suffix" {
                    return format!("({left}).ends_with({right})");
                }
                if *op == "str_slice" {
                    return format!(
                        "{{let range={right};({left}).get(range.f0..range.f1).ok_or(fault)?}}"
                    );
                }
                if *op == "str_equal" {
                    return format!("({left}) == ({right})");
                }
                if *op == "str_byte_at" {
                    return format!("*({left}).as_bytes().get({right}).ok_or(fault)?");
                }
                let ty = self.operand_ty(a, f);
                if let Type::Integer(integer) = ty {
                    let method = match *op {
                        "+" => "add",
                        "-" => "sub",
                        "*" => "mul",
                        _ => "",
                    };
                    if !method.is_empty() {
                        return if self.checks == OverflowChecks::Checked {
                            format!("({left}).checked_{method}({right}).ok_or(fault)?")
                        } else {
                            format!("({left}).wrapping_{method}({right})")
                        };
                    }
                    if *op == "/" || *op == "%" {
                        let method = if *op == "/" { "div" } else { "rem" };
                        // Division overflow traps in both Clust modes, including MIN % -1.
                        let call = format!("a.checked_{method}(b).ok_or(fault)?");
                        return format!("{{ let a = {left}; let b = {right}; if b == 0 {{ return Err(fault); }} {call} }}");
                    }
                    if *op == "<<" || *op == ">>" {
                        let signed =
                            matches!(self.operand_ty(b,f), Type::Integer(t) if t.is_signed());
                        let negative = if signed { "count < 0 || " } else { "" };
                        let method = if *op == "<<" {
                            "wrapping_shl"
                        } else {
                            "wrapping_shr"
                        };
                        let guard = if self.checks == OverflowChecks::Checked {
                            format!(
                                "if {negative}(count as u128) >= {} {{ return Err(fault); }}",
                                integer.bits()
                            )
                        } else {
                            String::new()
                        };
                        return format!("{{ let value = {left}; let count = {right}; {guard} value.{method}(count as u32) }}");
                    }
                }
                format!("({left}) {op} ({right})")
            }
            Operation::Aggregate(values) => {
                self.aggregate(&values.iter().map(operand).collect::<Vec<_>>(), target)
            }
            Operation::Enum(variant, values) => self.enum_value(
                *variant,
                &values.iter().map(operand).collect::<Vec<_>>(),
                target,
            ),
            Operation::Tag(v) => format!("({}).tag", operand(v)),
            Operation::TagPlace(p) => {
                format!("std::ptr::addr_of!((*({})).tag).read()", self.place(p, f).0)
            }
            Operation::Call(id, args)
            | Operation::CallStorage {
                function: id,
                arguments: args,
                ..
            }
            | Operation::CallView {
                function: id,
                arguments: args,
                ..
            } => format!(
                "f{id}({}{})?",
                if self.resources { "ctx," } else { "" },
                args.iter().map(operand).collect::<Vec<_>>().join(",")
            ),
            Operation::CallIndirect(callee, args, contract) if self.native_entries => {
                let arguments = args.iter().map(operand).collect::<Vec<_>>().join(",");
                let context = if self.resources { "ctx," } else { "" };
                let cases = contract
                    .targets
                    .iter()
                    .map(|target| format!("{target}=>f{target}({context}{arguments}),"))
                    .collect::<String>();
                format!("(match {} {{{cases}_=>Err(fault),}})?", operand(callee))
            }
            Operation::CallIndirect(callee, args, _) => format!(
                "({})({}{})?",
                operand(callee),
                if self.resources { "ctx," } else { "" },
                args.iter().map(operand).collect::<Vec<_>>().join(",")
            ),
        }
    }
}

fn shared_words(value: &str, count: usize) -> String {
    let words = (0..count)
        .map(|i| format!("{value}.f{i} as u64"))
        .collect::<Vec<_>>()
        .join(",");
    format!("[{words}]")
}
