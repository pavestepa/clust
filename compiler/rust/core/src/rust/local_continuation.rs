//! Owner-local continuations using the same checked storage and drop glue as
//! synchronous frames. A raw owning allocation keeps slot addresses stable;
//! no frame or borrowed descriptor is ever sent to another worker.
use super::*;
use std::fmt::Write;
mod calls;
mod io;

pub(super) fn runtime(out: &mut String, resources: bool) {
    let ty = if resources { "Context" } else { "()" };
    writeln!(out,"#[derive(Clone)] struct LocalContext{{state:std::rc::Rc<std::cell::RefCell<{ty}>>,cancel:clust_native::CancelToken}}\nimpl LocalContext{{fn new(state:{ty},cancel:clust_native::CancelToken)->Self{{Self{{state:std::rc::Rc::new(std::cell::RefCell::new(state)),cancel}}}} fn borrow_mut(&self)->std::cell::RefMut<'_,{ty}>{{self.state.borrow_mut()}}}}\nstruct LocalFrame<T>{{data:*mut T,finished:bool,resumption:Option<(LocalContext,Fault,usize)>}}\nimpl<T> LocalFrame<T>{{fn new(value:T)->Box<Self>{{Box::new(Self{{data:Box::into_raw(Box::new(value)),finished:false,resumption:None}})}}}}\nimpl<T> Drop for LocalFrame<T>{{fn drop(&mut self){{if !self.finished{{std::process::abort();}} unsafe{{drop(Box::from_raw(self.data));}}}}}}").unwrap();
}

#[allow(clippy::too_many_arguments)]
pub(super) fn emit(
    emitter: &Emitter,
    out: &mut String,
    id: usize,
    f: &Function,
    effects: &[bool],
    movable_tasks: &[bool],
    worker_phases: &[bool],
    sources: &[Source],
) {
    let phase_transfer_allowed = f.locals.iter().all(|local| {
        local.view.is_none()
            && !local.ty.contains_views()
            && !matches!(local.ty, Type::Pointer { .. })
    });
    let result = emitter.return_ty(f);
    writeln!(out,"type Done{id}=Box<dyn FnOnce(Result<{result},Fault>)->clust_native::Step>;\nstruct Frame{id}{{pc:usize,pending:Option<Fault>,done:Option<Done{id}>,").unwrap();
    for (i, local) in f.locals.iter().enumerate() {
        writeln!(
            out,
            "v{i}:MaybeUninit<{}>,",
            emitter.local_ty(local, emitter.captured_slot(f, i))
        )
        .unwrap();
        if owned_resource(emitter, f, i) {
            writeln!(
                out,
                "state{i}:S{},stamp{i}:u64,",
                emitter.type_id(&local.ty)
            )
            .unwrap();
        }
    }
    let cancel_raise = if emitter.resources {
        "context.borrow_mut().raise();"
    } else {
        ""
    };
    writeln!(out, "}}\nimpl clust_native::Runnable for LocalFrame<Frame{id}> {{ fn run(mut self:Box<Self>)->clust_native::Step {{let (context,fault,unwind)=self.resumption.take().unwrap();if context.cancel.cancelled(){{{cancel_raise}unsafe{{(*self.data).pending=Some(fault);(*self.data).pc=unwind;}}}}resume{id}(self,context)}} }}\nfn start{id}(context:LocalContext,").unwrap();
    for (i, &local) in f.parameters.iter().enumerate() {
        writeln!(out, "a{i}:{},", emitter.local_ty(&f.locals[local], false)).unwrap();
    }
    writeln!(out,"done:Done{id})->clust_native::Step{{let frame=LocalFrame::new(Frame{id}{{pc:{},pending:None,done:Some(done),",f.entry).unwrap();
    for (i, local) in f.locals.iter().enumerate() {
        let arg = f.parameters.iter().position(|&local| local == i);
        let initial = arg.map_or_else(
            || "MaybeUninit::uninit()".into(),
            |arg| format!("MaybeUninit::new(a{arg})"),
        );
        writeln!(out, "v{i}:{initial},").unwrap();
        if owned_resource(emitter, f, i) {
            let state = if arg.is_some() { "LIVE" } else { "VACANT" };
            let stamp = if arg.is_some() {
                // End the RefMut before stamping another owned argument
                // in the same frame initializer (for example select).
                "{let stamp=context.borrow_mut().stamp();stamp}"
            } else {
                "0"
            };
            writeln!(
                out,
                "state{i}:S{}::{state},stamp{i}:{stamp},",
                emitter.type_id(&local.ty)
            )
            .unwrap();
        }
    }
    writeln!(out,"}});clust_native::Step::Ready(Box::new(move||resume{id}(frame,context)))}}\nfn resume{id}(mut frame:Box<LocalFrame<Frame{id}>>,context:LocalContext)->clust_native::Step{{unsafe{{let data=frame.data;let mut guard=context.borrow_mut();let ctx=&mut *guard;let mut pc=(*data).pc;let mut pending=(*data).pending;").unwrap();
    aliases(emitter, out, f);
    out.push_str("loop { match pc {\n");
    for (block_id, block) in f.blocks.iter().enumerate() {
        let (file, line, column) = sources
            .get(block.span.source.0)
            .map(|source| {
                let (line, column) = source.location(block.span.start).unwrap_or((0, 0));
                (source.name.as_str(), line, column)
            })
            .unwrap_or(("<source>", 0, 0));
        writeln!(
            out,
            "{block_id}=>{{let fault=Fault{{file:{file:?},line:{line},column:{column}}};"
        )
        .unwrap();
        match &block.terminator {
            Terminator::Goto(next) => writeln!(out, "pc={next};").unwrap(),
            Terminator::EndStorage { locals, next } => {
                if matches!(f.blocks[*next].terminator, Terminator::ResumePanic) {
                    // Preserve the fault and frame until the linked child has
                    // released its arguments. A second visit skips this slot.
                    for slot in mir::suspension::linked_handle_slots(f) {
                        writeln!(out,"if (*s{slot}).live {{let task=l{slot}.read();(*s{slot}).live=false;(*data).pc={block_id};(*data).pending=pending;drop(guard);return task.cancel(move||resume{id}(frame,context));}}").unwrap();
                    }
                }
                if emitter.resources {
                    out.push_str(&emitter.end_storage(locals, f));
                }
                writeln!(out, "pc={next};").unwrap();
            }
            Terminator::Branch { condition, yes, no } => writeln!(
                out,
                "pc=if {} {{{yes}}} else {{{no}}};",
                emitter.operand(condition)
            )
            .unwrap(),
            Terminator::Return(value) => {
                if let Operand::Local(local) = value {
                    if emitter.resources {
                        out.push_str(&emitter.forget(&Place::local(*local), f));
                    }
                }
                writeln!(out, "let result=Ok({});", operand(emitter, f, value)).unwrap();
                finish(emitter, out, f);
            }
            Terminator::ResumePanic => {
                out.push_str("let result=Err(pending.expect(\"invalid panic edge\"));\n");
                finish(emitter, out, f);
            }
            Terminator::Unreachable => out.push_str("unreachable!();\n"),
            Terminator::CheckPlace {
                place,
                next,
                unwind,
            } => {
                let (address, _) = emitter.place(place, f);
                let raise = raise(emitter);
                writeln!(out,"let result:Result<(),Fault>=(||{{let _={address};Ok(())}})();if let Err(e)=result{{{raise}pending=Some(e);pc={unwind};continue;}}pc={next};").unwrap();
            }
            Terminator::Evaluate {
                operation,
                destination,
                next,
                unwind,
            } => {
                if mir::suspension::wait(operation) {
                    calls::wait(
                        emitter,
                        out,
                        id,
                        f,
                        destination,
                        operation,
                        *next,
                        *unwind,
                        effects,
                        movable_tasks,
                    );
                } else if mir::suspension::suspends(operation, effects) {
                    calls::call(
                        emitter,
                        out,
                        id,
                        f,
                        operation,
                        destination,
                        *next,
                        *unwind,
                        effects,
                    );
                } else if let Operation::Call(target, args) = operation {
                    if phase_transfer_allowed
                        && worker_phases[*target]
                        && destination.projections.is_empty()
                        && f.locals[destination.local].view.is_none()
                    {
                        calls::worker_phase(
                            emitter,
                            out,
                            id,
                            f,
                            *target,
                            args,
                            destination.local,
                            *next,
                            *unwind,
                        );
                    } else {
                        ordinary(emitter, out, f, operation, destination, *next, *unwind);
                    }
                } else {
                    ordinary(emitter, out, f, operation, destination, *next, *unwind);
                }
            }
        }
        out.push_str("}\n");
    }
    out.push_str("_=>unreachable!(),} } } }\n");
}

fn owned_resource(emitter: &Emitter, f: &Function, i: usize) -> bool {
    f.locals[i].view.is_none() && emitter.resource(&f.locals[i].ty)
}
fn operand(emitter: &Emitter, f: &Function, value: &Operand) -> String {
    match value {
        Operand::Address(place) => emitter.view(place, f),
        _ => emitter.operand(value),
    }
}
fn raise(emitter: &Emitter) -> &'static str {
    if emitter.resources {
        "ctx.raise();"
    } else {
        ""
    }
}

fn aliases(emitter: &Emitter, out: &mut String, f: &Function) {
    for (i, local) in f.locals.iter().enumerate() {
        writeln!(
            out,
            "let l{i}=std::ptr::addr_of_mut!((*data).v{i}).cast::<{}>();",
            emitter.local_ty(local, emitter.captured_slot(f, i))
        )
        .unwrap();
        if owned_resource(emitter, f, i) {
            writeln!(out,"let s{i}=std::ptr::addr_of_mut!((*data).state{i});let stamp{i}=std::ptr::addr_of_mut!((*data).stamp{i});").unwrap();
        }
    }
}

fn finish(emitter: &Emitter, out: &mut String, f: &Function) {
    for i in 0..f.locals.len() {
        if owned_resource(emitter, f, i) {
            writeln!(out, "if (*s{i}).live{{std::process::abort();}}").unwrap();
        }
    }
    out.push_str("let done=(*data).done.take().expect(\"continuation completed twice\");frame.finished=true;drop(guard);drop(frame);return done(result);\n");
}

fn ordinary(
    emitter: &Emitter,
    out: &mut String,
    f: &Function,
    operation: &Operation,
    destination: &Place,
    next: usize,
    unwind: usize,
) {
    if emitter.resources {
        out.push_str(&emitter.evaluate_resource(operation, destination, f, unwind));
    } else {
        let (dest, ty) = emitter.place(destination, f);
        let expression = emitter.operation(operation, &ty, f);
        writeln!(out,"let result:Result<(),Fault>=(||{{let value={expression};({dest}).write(value);Ok(())}})();if let Err(e)=result{{pending=Some(e);pc={unwind};continue;}}").unwrap();
    }
    writeln!(out, "pc={next};").unwrap();
}
