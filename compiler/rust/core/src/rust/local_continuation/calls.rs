//! Split only at verified staged call and wait boundaries. The parent frame is
//! retained by the child completion callback until the child exits.
use super::*;

#[allow(clippy::too_many_arguments)]
pub(super) fn wait(
    emitter: &Emitter,
    out: &mut String,
    id: usize,
    f: &Function,
    destination: &Place,
    operation: &Operation,
    next: usize,
    unwind: usize,
    effects: &[bool],
    movable_tasks: &[bool],
) {
    if let Operation::Spawn(target, args) = operation {
        let mut arguments = String::new();
        for (index, arg) in args.iter().enumerate() {
            writeln!(out, "let arg{index}={};", operand(emitter, f, arg)).unwrap();
            write!(arguments, "arg{index},").unwrap();
        }
        for place in mir::dataflow::consumed(f, operation) {
            out.push_str(&emitter.forget(&place, f));
        }
        out.push_str(
            "let parent_cancel=context.cancel.clone();(*data).pending=pending;drop(guard);\n",
        );
        let kind = if args.iter().any(|arg| matches!(arg, Operand::Address(_))) {
            Completion::LinkedSpawn
        } else {
            Completion::Direct
        };
        completion(emitter, out, id, f, destination, next, unwind, kind);
        let context = if emitter.resources {
            "Context{clock:0,panicking:false,weak:std::collections::BTreeMap::new()}"
        } else {
            "()"
        };
        writeln!(out,"return clust_native::Task::spawn(&parent_cancel,move|child_cancel,child_done|{{if child_cancel.cancelled(){{").unwrap();
        if emitter.resources {
            writeln!(out, "let mut ctx={context};ctx.raise();").unwrap();
            for (index, arg) in args.iter().enumerate().rev() {
                if let Operand::Local(local) = arg {
                    let ty = &f.locals[*local].ty;
                    if emitter.resource(ty) {
                        let t = emitter.type_id(ty);
                        writeln!(out,"let mut arg{index}=arg{index};let mut staged=S{t}::LIVE;let _=drop{t}(&mut ctx,std::ptr::addr_of_mut!(arg{index}),std::ptr::addr_of_mut!(staged),fault);").unwrap();
                    }
                }
            }
        }
        out.push_str("return child_done(Err(fault));}\n");
        if movable_tasks[*target] {
            let context_argument = if emitter.resources {
                "&mut child_context,"
            } else {
                ""
            };
            writeln!(out,"clust_native::Step::Offload(clust_native::Offload::new(move||{{let mut child_context={context};unsafe{{f{target}({context_argument}{arguments})}}}},child_done))").unwrap();
        } else {
            writeln!(
                out,
                "let child_context=LocalContext::new({context},child_cancel);"
            )
            .unwrap();
            if effects[*target] {
                writeln!(out, "start{target}(child_context,{arguments}child_done)").unwrap();
            } else {
                let context = if emitter.resources {
                    "&mut *child_context.borrow_mut(),"
                } else {
                    ""
                };
                writeln!(
                    out,
                    "let result=f{target}({context}{arguments});child_done(result)"
                )
                .unwrap();
            }
        }
        out.push_str("},move|task|done(Ok(task)));\n");
        return;
    }
    if let Operation::Unary(kind @ ("task_join" | "task_cancel"), value) = operation {
        writeln!(out, "let task={};", operand(emitter, f, value)).unwrap();
        for place in mir::dataflow::consumed(f, operation) {
            out.push_str(&emitter.forget(&place, f));
        }
        out.push_str("(*data).pending=pending;drop(guard);\n");
        completion(
            emitter,
            out,
            id,
            f,
            destination,
            next,
            unwind,
            Completion::Wait,
        );
        if *kind == "task_cancel" {
            out.push_str("return task.cancel(move||done(Ok(())));\n");
        } else {
            out.push_str("return task.join(done);\n");
        }
        return;
    }
    if super::io::wait(emitter, out, id, f, destination, operation, next, unwind) {
        return;
    }
    let Operation::Unary(kind, value) = operation else {
        unreachable!()
    };
    if *kind == "task_sleep" {
        writeln!(out,"let Some(deadline)=std::time::Instant::now().checked_add(std::time::Duration::from_millis({})) else{{{}pending=Some(fault);pc={unwind};continue;}};",emitter.operand(value),raise(emitter)).unwrap();
    }
    writeln!(
        out,
        "l{}.write(());(*data).pc={next};(*data).pending=pending;drop(guard);",
        destination.local
    )
    .unwrap();
    if *kind == "task_sleep" {
        out.push_str("let token=context.cancel.clone();");
    }
    writeln!(out, "frame.resumption=Some((context,fault,{unwind}));").unwrap();
    if *kind == "task_sleep" {
        out.push_str("return clust_native::Step::SleepCancelable(deadline,frame,token);\n");
    } else {
        out.push_str("return clust_native::Step::Ready(frame);\n");
    }
}

#[allow(clippy::too_many_arguments)]
pub(super) fn call(
    emitter: &Emitter,
    out: &mut String,
    id: usize,
    f: &Function,
    operation: &Operation,
    destination: &Place,
    next: usize,
    unwind: usize,
    effects: &[bool],
) {
    let (args, indirect) = match operation {
        Operation::Call(_, args)
        | Operation::CallView {
            arguments: args, ..
        }
        | Operation::CallStorage {
            arguments: args, ..
        } => (args, None),
        Operation::CallIndirect(callee, args, _) => (args, Some(callee)),
        _ => unreachable!(),
    };
    let mut arguments = String::new();
    out.push_str("let prepared:Result<_,Fault>=(||{\n");
    let selected = if let Some(callee) = indirect {
        writeln!(out, "let selected={};", operand(emitter, f, callee)).unwrap();
        "selected,"
    } else {
        ""
    };
    for (i, arg) in args.iter().enumerate() {
        writeln!(out, "let arg{i}={};", operand(emitter, f, arg)).unwrap();
        write!(arguments, "arg{i},").unwrap();
    }
    if emitter.resources {
        for place in mir::dataflow::consumed(f, operation) {
            out.push_str(&emitter.forget(&place, f));
        }
    }
    writeln!(out,"Ok(({selected}{arguments}))}})();let ({selected}{arguments})=match prepared{{Ok(values)=>values,Err(e)=>{{{}pending=Some(e);pc={unwind};continue;}}}};",raise(emitter)).unwrap();
    out.push_str("(*data).pending=pending;drop(guard);let child_context=context.clone();\n");
    completion(
        emitter,
        out,
        id,
        f,
        destination,
        next,
        unwind,
        Completion::Direct,
    );
    match operation {
        Operation::Call(callee, _)
        | Operation::CallView {
            function: callee, ..
        }
        | Operation::CallStorage {
            function: callee, ..
        } => writeln!(out, "return start{callee}(child_context,{arguments}done);").unwrap(),
        Operation::CallIndirect(_, _, contract) => {
            out.push_str("return match selected {\n");
            for target in &contract.targets {
                if effects[*target] {
                    writeln!(
                        out,
                        "{target}=>start{target}(child_context,{arguments}done),"
                    )
                    .unwrap();
                } else {
                    let context = if emitter.resources {
                        "&mut *child_context.borrow_mut(),"
                    } else {
                        ""
                    };
                    writeln!(
                        out,
                        "{target}=>{{let result=f{target}({context}{arguments});done(result)}},"
                    )
                    .unwrap();
                }
            }
            out.push_str("_=>done(Err(fault)),};\n");
        }
        _ => unreachable!(),
    }
}

enum Completion {
    Direct,
    Wait,
    LinkedSpawn,
}

#[allow(clippy::too_many_arguments)]
fn completion(
    emitter: &Emitter,
    out: &mut String,
    id: usize,
    f: &Function,
    destination: &Place,
    next: usize,
    unwind: usize,
    kind: Completion,
) {
    let slot = destination.local;
    let ty = &f.locals[slot].ty;
    let local_ty = emitter.local_ty(&f.locals[slot], false);
    writeln!(out,"let done:Box<dyn FnOnce(Result<{local_ty},Fault>)->clust_native::Step>=Box::new(move|result|{{unsafe{{let data=frame.data;match result{{Ok(mut value)=>{{").unwrap();
    out.push_str("if context.cancel.cancelled(){\n");
    if matches!(kind, Completion::LinkedSpawn) {
        // Cancellation at publication happens before a local can own this handle.
        writeln!(out,"context.borrow_mut().raise();(*data).pending=Some(fault);(*data).pc={unwind};return value.cancel(move||resume{id}(frame,context));").unwrap();
    } else {
        if emitter.resources {
            out.push_str("let mut guard=context.borrow_mut();let ctx=&mut *guard;ctx.raise();\n");
            if owned_resource(emitter, f, slot) {
                let t = emitter.type_id(ty);
                writeln!(out,"let mut staged=S{t}::LIVE;let _=drop{t}(ctx,std::ptr::addr_of_mut!(value),std::ptr::addr_of_mut!(staged),fault);").unwrap();
            }
        }
        writeln!(out, "(*data).pending=Some(fault);(*data).pc={unwind};").unwrap();
    }
    out.push_str("}else{");
    writeln!(
        out,
        "let target=std::ptr::addr_of_mut!((*data).v{slot}).cast::<{local_ty}>();"
    )
    .unwrap();
    if owned_resource(emitter, f, slot) {
        let t = emitter.type_id(ty);
        writeln!(out,"let mut guard=context.borrow_mut();let ctx=&mut *guard;let state=std::ptr::addr_of_mut!((*data).state{slot});if let Err(e)=drop{t}(ctx,target,state,fault){{let mut staged=S{t}::LIVE;let _=drop{t}(ctx,std::ptr::addr_of_mut!(value),std::ptr::addr_of_mut!(staged),fault);(*data).pending=Some(e);(*data).pc={unwind};}}else{{target.write(value);state.write(S{t}::LIVE);(*data).stamp{slot}=ctx.stamp();(*data).pc={next};}}").unwrap();
    } else {
        writeln!(out, "target.write(value);(*data).pc={next};").unwrap();
    }
    let raise = if matches!(kind, Completion::Wait) && emitter.resources {
        "context.borrow_mut().raise();"
    } else {
        ""
    };
    writeln!(out,"}}}},Err(e)=>{{{raise}(*data).pending=Some(e);(*data).pc={unwind};}}}}}}clust_native::Step::Ready(Box::new(move||resume{id}(frame,context)))}});").unwrap();
}

/// Only copied scalar inputs cross the worker boundary. The continuation,
/// cleanup state and live loans stay on their original scheduler.
#[allow(clippy::too_many_arguments)]
pub(super) fn worker_phase(
    emitter: &Emitter,
    out: &mut String,
    id: usize,
    f: &Function,
    target: usize,
    args: &[Operand],
    slot: usize,
    next: usize,
    unwind: usize,
) {
    let mut arguments = String::new();
    for (index, arg) in args.iter().enumerate() {
        writeln!(out, "let arg{index}={};", operand(emitter, f, arg)).unwrap();
        write!(arguments, "arg{index},").unwrap();
    }
    let (setup, context_arg) = if emitter.resources {
        ("let mut worker_context=Context{clock:0,panicking:false,weak:std::collections::BTreeMap::new()};","&mut worker_context,")
    } else {
        ("", "")
    };
    let raise = if emitter.resources {
        "context.borrow_mut().raise();"
    } else {
        ""
    };
    writeln!(out,"(*data).pending=pending;drop(guard);return clust_native::Step::Offload(clust_native::Offload::new(move||{{{setup}unsafe{{f{target}({context_arg}{arguments})}}}},move|result|{{let data=frame.data;match result{{Ok(value)=>{{(*data).v{slot}.write(value);(*data).pc={next};}},Err(error)=>{{{raise}(*data).pending=Some(error);(*data).pc={unwind};}}}}resume{id}(frame,context)}}));").unwrap();
}
