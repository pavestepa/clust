//! Initial native continuation emission for checked scalar MIR.
use super::*;
use std::fmt::Write;

pub(super) fn runtime(out: &mut String) {
    out.push_str("mod clust_native {\n");
    // The standalone backend and runtime crate use the same executor source.
    let continuation = inline_modules(
        include_str!("../../../../../runtime/src/continuation.rs"),
        &[(
            "mod workers;",
            include_str!("../../../../../runtime/src/continuation/workers.rs"),
        )],
    );
    out.push_str(&continuation);
    out.push_str("\n}\nstruct ScalarSlot<T>(Option<T>);\nimpl<T:Copy> ScalarSlot<T> { fn read(&self)->T { self.0.expect(\"uninitialized continuation slot\") } fn write(&mut self,value:T) { self.0=Some(value); } fn clear(&mut self) { self.0=None; } }\n");
    // Keep platform drivers in the generated compilation unit, so installed
    // compilers do not depend on a checkout of the runtime source tree.
    let framed = inline_modules(
        include_str!("../../../../../runtime/src/io/readiness/framed.rs"),
        &[(
            "mod scan;",
            include_str!("../../../../../runtime/src/io/readiness/framed/scan.rs"),
        )],
    );
    let readiness = inline_modules(
        include_str!("../../../../../runtime/src/io/readiness.rs"),
        &[
            (
                "mod files;",
                include_str!("../../../../../runtime/src/io/readiness/files.rs"),
            ),
            ("pub mod framed;", &framed),
            (
                "mod operation;",
                include_str!("../../../../../runtime/src/io/readiness/operation.rs"),
            ),
            (
                "mod poller;",
                include_str!("../../../../../runtime/src/io/readiness/poller.rs"),
            ),
        ],
    );
    let tcp = inline_modules(
        include_str!("../../../../../runtime/src/io/tcp.rs"),
        &[(
            "mod buffered;",
            include_str!("../../../../../runtime/src/io/tcp/buffered.rs"),
        )],
    );
    let io = inline_modules(
        include_str!("../../../../../runtime/src/io.rs"),
        &[
            ("pub mod readiness;", &readiness),
            (
                "pub mod socket;",
                include_str!("../../../../../runtime/src/io/socket.rs"),
            ),
            ("pub mod tcp;", &tcp),
        ],
    );
    let uring = inline_modules(
        include_str!("../../../../../runtime/src/uring.rs"),
        &[(
            "mod operation;",
            include_str!("../../../../../runtime/src/uring/operation.rs"),
        )],
    );
    out.push_str(
        "#[cfg(any(target_os=\"linux\",target_os=\"macos\"))] use clust_native as continuation;\n",
    );
    writeln!(
        out,
        "#[cfg(any(target_os=\"linux\",target_os=\"macos\"))] mod io {{\n{io}\n}}"
    )
    .unwrap();
    writeln!(out, "#[cfg(target_os=\"linux\")] mod uring {{\n{uring}\n}}").unwrap();
    out.push_str(r#"
fn clust_root<T:'static>(start: impl FnOnce(Box<dyn FnOnce(T)->clust_native::Step>)->clust_native::Step+'static)->T {
    #[cfg(any(target_os="linux",target_os="macos"))]
    {
        let mut driver=io::IoDriver::from_environment(256).expect("Clust I/O driver initialization failed");
        clust_native::root_with_driver(start,&mut driver).expect("Clust I/O driver failed")
    }
    #[cfg(not(any(target_os="linux",target_os="macos")))]
    { clust_native::root(start) }
}
unsafe fn clust_read_file_block(fd:i32,offset:u64,token:clust_native::CancelToken,done:impl FnOnce(i32,[u8;4096])->clust_native::Step+'static)->clust_native::Step {
    #[cfg(any(target_os="linux",target_os="macos"))]
    { io::read_file_block(unsafe{std::os::fd::BorrowedFd::borrow_raw(fd)},offset,done).with_cancel(token) }
    #[cfg(not(any(target_os="linux",target_os="macos")))]
    { clust_native::Step::Ready(Box::new(move||done(-1,[0;4096]))) }
}
unsafe fn clust_write_file_block(fd:i32,offset:u64,bytes:[u8;4096],start:usize,count:usize,token:clust_native::CancelToken,done:impl FnOnce(i32)->clust_native::Step+'static)->clust_native::Step {
    #[cfg(any(target_os="linux",target_os="macos"))]
    { io::write_file_block(unsafe{std::os::fd::BorrowedFd::borrow_raw(fd)},offset,bytes,start,count,done).with_cancel(token) }
    #[cfg(not(any(target_os="linux",target_os="macos")))]
    { clust_native::Step::Ready(Box::new(move||done(-1))) }
}
fn clust_tcp_listen(address:[u8;4],port:u16,done:impl FnOnce(i32,u16)->clust_native::Step+'static)->clust_native::Step {
    #[cfg(any(target_os="linux",target_os="macos"))]
    { io::socket::listen(address,port,done) }
    #[cfg(not(any(target_os="linux",target_os="macos")))]
    { clust_native::Step::Ready(Box::new(move||done(-1,0))) }
}
fn clust_tcp_connect(address:[u8;4],port:u16,token:clust_native::CancelToken,done:impl FnOnce(i32)->clust_native::Step+'static)->clust_native::Step {
    #[cfg(any(target_os="linux",target_os="macos"))]
    { io::socket::connect(address,port,token,done) }
    #[cfg(not(any(target_os="linux",target_os="macos")))]
    { clust_native::Step::Ready(Box::new(move||done(-1))) }
}
unsafe fn clust_tcp_accept(fd:i32,token:clust_native::CancelToken,done:impl FnOnce(i32)->clust_native::Step+'static)->clust_native::Step {
    #[cfg(any(target_os="linux",target_os="macos"))]
    { io::socket::accept(unsafe{std::os::fd::BorrowedFd::borrow_raw(fd)},token,done) }
    #[cfg(not(any(target_os="linux",target_os="macos")))]
    { clust_native::Step::Ready(Box::new(move||done(-1))) }
}
unsafe fn clust_discard_fd(fd:i32) {
    #[cfg(unix)] { if fd>=0 { use std::os::fd::FromRawFd; drop(unsafe{std::os::fd::OwnedFd::from_raw_fd(fd)}); } }
}
unsafe fn clust_socket_read_block(fd:i32,count:usize,token:clust_native::CancelToken,done:impl FnOnce(i32,[u8;4096])->clust_native::Step+'static)->clust_native::Step {
    #[cfg(any(target_os="linux",target_os="macos"))]
    { io::socket::receive(unsafe{std::os::fd::BorrowedFd::borrow_raw(fd)},count,token,done) }
    #[cfg(not(any(target_os="linux",target_os="macos")))]
    { clust_native::Step::Ready(Box::new(move||done(-1,[0;4096]))) }
}
unsafe fn clust_socket_write_block(fd:i32,bytes:[u8;4096],start:usize,count:usize,token:clust_native::CancelToken,done:impl FnOnce(i32)->clust_native::Step+'static)->clust_native::Step {
    #[cfg(any(target_os="linux",target_os="macos"))]
    { io::socket::send(unsafe{std::os::fd::BorrowedFd::borrow_raw(fd)},bytes,start,count,token,done) }
    #[cfg(not(any(target_os="linux",target_os="macos")))]
    { clust_native::Step::Ready(Box::new(move||done(-1))) }
}
"#);
}

fn inline_modules(source: &str, modules: &[(&str, &str)]) -> String {
    let mut source = source.to_owned();
    for (declaration, body) in modules {
        let definition = format!("{} {{\n{body}\n}}", declaration.trim_end_matches(';'));
        assert!(
            source.contains(declaration),
            "runtime module declaration changed: {declaration}"
        );
        source = source.replacen(declaration, &definition, 1);
    }
    source
}

pub(super) fn emit(
    emitter: &Emitter,
    out: &mut String,
    id: usize,
    f: &Function,
    effects: &[bool],
    sources: &[Source],
) {
    let result = emitter.ty(&f.result);
    let liveness = mir::dataflow::liveness(f);
    let mut saved: mir::dataflow::Locals = f.parameters.iter().copied().collect();
    for (block_id, block) in f.blocks.iter().enumerate() {
        if let Terminator::Evaluate {
            operation,
            destination,
            ..
        } = &block.terminator
        {
            if mir::suspension::suspends(operation, effects) {
                saved.extend(mir::suspension::retained(f, block_id, &liveness));
                saved.insert(destination.local);
            }
        }
    }
    writeln!(out, "type Done{id} = Box<dyn FnOnce(Result<{result},Fault>) -> clust_native::Step>;\nstruct Frame{id} {{ pc:usize,pending:Option<Fault>,done:Done{id},").unwrap();
    for (i, local) in f.locals.iter().enumerate() {
        if !saved.contains(&i) {
            continue;
        }
        writeln!(out, "v{i}:ScalarSlot<{}>,", emitter.ty(&local.ty)).unwrap();
    }
    writeln!(out, "}}\nfn start{id}(").unwrap();
    for (i, local) in f.parameters.iter().enumerate() {
        writeln!(out, "a{i}:{},", emitter.ty(&f.locals[*local].ty)).unwrap();
    }
    writeln!(
        out,
        "done:Done{id}) -> clust_native::Step {{\nlet frame=Box::new(Frame{id} {{pc:{},pending:None,done,",
        f.entry
    )
    .unwrap();
    for i in 0..f.locals.len() {
        if !saved.contains(&i) {
            continue;
        }
        let initial = f
            .parameters
            .iter()
            .position(|&local| local == i)
            .map_or_else(
                || "ScalarSlot(None)".into(),
                |arg| format!("ScalarSlot(Some(a{arg}))"),
            );
        writeln!(out, "v{i}:{initial},").unwrap();
    }
    writeln!(out,"}});clust_native::Step::Ready(frame) }}\nimpl clust_native::Runnable for Frame{id} {{ fn run(self:Box<Self>)->clust_native::Step {{resume{id}(self)}} }}\nfn resume{id}(mut frame:Box<Frame{id}>) -> clust_native::Step {{").unwrap();
    for (i, local) in f.locals.iter().enumerate() {
        if !saved.contains(&i) {
            writeln!(
                out,
                "let mut temporary{i}=ScalarSlot::<{}>(None);",
                emitter.ty(&local.ty)
            )
            .unwrap();
        }
    }
    out.push_str("loop { match frame.pc {\n");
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
            "{block_id} => {{ let fault=Fault {{file:{file:?},line:{line},column:{column}}};"
        )
        .unwrap();
        // Borrow slots only during a single evaluation, never across suspension.
        for i in 0..f.locals.len() {
            let place = if saved.contains(&i) {
                format!("frame.v{i}")
            } else {
                format!("temporary{i}")
            };
            writeln!(out, "let l{i}=&mut {place};").unwrap();
        }
        match &block.terminator {
            Terminator::Goto(next) => writeln!(out,"frame.pc={next};").unwrap(),
            Terminator::EndStorage { locals,next } => {
                for local in locals { writeln!(out,"l{local}.clear();").unwrap(); }
                writeln!(out,"frame.pc={next};").unwrap();
            }
            Terminator::Branch {condition,yes,no} => writeln!(out,"frame.pc=if {} {{ {yes} }} else {{ {no} }};",emitter.operand(condition)).unwrap(),
            Terminator::Return(value) => writeln!(out,"let result=Ok({});return (frame.done)(result);",emitter.operand(value)).unwrap(),
            Terminator::ResumePanic => writeln!(out,"let error=frame.pending.expect(\"invalid panic edge\");return (frame.done)(Err(error));").unwrap(),
            Terminator::Unreachable => out.push_str("unreachable!();\n"),
            Terminator::CheckPlace { place,next,.. } => writeln!(out,"let _=l{}.read();frame.pc={next};",place.local).unwrap(),
            Terminator::Evaluate { operation,destination,next,unwind } => {
                let retained=mir::suspension::retained(f,block_id,&liveness);
                evaluation(emitter,out,id,f,effects,operation,destination,*next,*unwind,&retained);
            }
        }
        out.push_str("}\n");
    }
    out.push_str("_ => unreachable!(),\n} } }\n");
}

#[allow(clippy::too_many_arguments)]
fn evaluation(
    emitter: &Emitter,
    out: &mut String,
    _id: usize,
    f: &Function,
    effects: &[bool],
    operation: &Operation,
    destination: &Place,
    next: BlockId,
    unwind: BlockId,
    retained: &mir::dataflow::Locals,
) {
    if let Operation::Unary(kind @ ("task_yield" | "task_sleep"), value) = operation {
        let slot = destination.local;
        if *kind == "task_sleep" {
            writeln!(out,"let Some(deadline)=std::time::Instant::now().checked_add(std::time::Duration::from_millis({})) else {{ frame.pending=Some(fault);frame.pc={unwind};continue; }};",emitter.operand(value)).unwrap();
        }
        clear_dead(out, f, retained);
        let step = if *kind == "task_sleep" {
            "SleepUntil(deadline,"
        } else {
            "Ready("
        };
        writeln!(
            out,
            "frame.v{slot}.write(());frame.pc={next};return clust_native::Step::{step}frame); "
        )
        .unwrap();
    } else if let Operation::Call(callee, args) = operation {
        if effects[*callee] {
            let slot = destination.local;
            let args = args
                .iter()
                .map(|arg| emitter.operand(arg))
                .collect::<Vec<_>>();
            let mut parameters = String::new();
            for (i, arg) in args.iter().enumerate() {
                writeln!(out, "let arg{i}={arg};").unwrap();
                write!(parameters, "arg{i},").unwrap();
            }
            clear_dead(out, f, retained);
            writeln!(out,"return start{callee}({parameters} Box::new(move |result| {{match result {{Ok(value)=>{{frame.v{slot}.write(value);frame.pc={next};}},Err(error)=>{{frame.pending=Some(error);frame.pc={unwind};}}}} clust_native::Step::Ready(frame) }}));").unwrap();
            return;
        }
        ordinary(emitter, out, f, operation, destination, next, unwind);
    } else {
        ordinary(emitter, out, f, operation, destination, next, unwind);
    }
}

fn clear_dead(out: &mut String, f: &Function, retained: &mir::dataflow::Locals) {
    for local in 0..f.locals.len() {
        if !retained.contains(&local) {
            writeln!(out, "l{local}.clear();").unwrap();
        }
    }
}

fn ordinary(
    emitter: &Emitter,
    out: &mut String,
    f: &Function,
    operation: &Operation,
    destination: &Place,
    next: BlockId,
    unwind: BlockId,
) {
    let (dest, ty) = emitter.place(destination, f);
    let mut value = emitter.operation(operation, &ty, f);
    if matches!(operation, Operation::Call(..)) {
        value = format!("unsafe {{ {value} }}");
    }
    writeln!(out,"let result:Result<(),Fault>=(||{{let value={value};({dest}).write(value);Ok(())}})();match result {{Ok(())=>frame.pc={next},Err(e)=>{{frame.pending=Some(e);frame.pc={unwind};}}}}").unwrap();
}
