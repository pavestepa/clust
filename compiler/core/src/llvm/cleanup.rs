//! Track initialized inline resources and lower lexical MIR cleanup groups.
use super::*;

pub(super) fn owners(
    program: &mir::Program,
    f: &Function,
    targets: &weak::Targets,
) -> Result<Vec<(usize, usize)>, String> {
    let owners: Vec<_> = f
        .locals
        .iter()
        .enumerate()
        .filter(|(_, l)| l.view.is_none())
        .filter_map(|(id, l)| {
            (if matches!(l.ty, Type::Class { .. }) {
                targets.get(&l.ty.class_key()).copied()
            } else {
                None
            })
            .or_else(|| program.destructors.entry(&l.ty))
            .map(|drop| (id, drop))
        })
        .collect();
    for block in &f.blocks {
        if let Terminator::Evaluate { destination, .. } = &block.terminator {
            if !destination.projections.is_empty()
                && mir::verify::place_type(f, destination).is_some_and(|ty| {
                    program.destructors.entry(&ty).is_some()
                        || (matches!(ty, Type::Class { .. })
                            && targets.contains_key(&ty.class_key()))
                })
            {
                return Err("resource replacement through a view requires general cleanup".into());
            }
        }
    }
    for block in &f.blocks {
        if let Terminator::Evaluate {
            operation,
            destination,
            ..
        } = &block.terminator
        {
            if destination.projections.is_empty()
                && owners.iter().any(|(id, _)| *id == destination.local)
            {
                let supported = match operation {
                    Operation::AllocateClass(_)
                    | Operation::Call(..)
                    | Operation::CallIndirect(..)
                    | Operation::CompleteClass(Operand::Local(_))
                    | Operation::Use(Operand::Local(_)) => true,
                    Operation::Move(source) => source.projections.is_empty(),
                    _ => false,
                };
                if !supported {
                    return Err("resource initialization requires general cleanup".into());
                }
            }
        }
    }
    Ok(owners)
}

impl Body<'_> {
    pub(super) fn forget_consumed(&mut self, op: &Operation) {
        for place in mir::dataflow::consumed(self.f, op) {
            if self.owners.iter().any(|(id, _)| *id == place.local) {
                writeln!(self.out, "  store i64 0, ptr %stamp{}", place.local).unwrap();
            }
        }
    }

    pub(super) fn replace_owner(
        &mut self,
        id: usize,
        drop: usize,
        ty: &str,
        value: &str,
        complete: bool,
        unwind: usize,
    ) {
        let stamp = self.tmp(format!("load i64, ptr %stamp{id}"));
        let live = self.tmp(format!("icmp ne i64 {stamp}, 0"));
        let n = self.serial;
        writeln!(self.out,"  br i1 {live}, label %replace{n}, label %assign{n}\nreplace{n}:\n  store i64 0, ptr %stamp{id}\n  call i8 @clust.f{drop}(ptr %fault, ptr %l{id})").unwrap();
        let failed = self.tmp("load i1, ptr %fault".into());
        if complete {
            writeln!(self.out,"  br i1 {failed}, label %discard{n}, label %assign{n}\ndiscard{n}:\n  store {ty} {value}, ptr %l{id}\n  store i1 false, ptr %drop_fault\n  call i8 @clust.f{drop}(ptr %drop_fault, ptr %l{id})").unwrap();
            let second = self.tmp("load i1, ptr %drop_fault".into());
            writeln!(self.out,"  br i1 {second}, label %double{n}, label %b{unwind}\ndouble{n}:\n  call void @abort()\n  unreachable").unwrap();
        } else {
            writeln!(
                self.out,
                "  br i1 {failed}, label %b{unwind}, label %assign{n}"
            )
            .unwrap();
        }
        writeln!(self.out, "assign{n}:").unwrap();
        if complete {
            self.initialize(id);
        }
    }

    pub(super) fn initialize(&mut self, id: usize) {
        let clock = self.tmp("load i64, ptr %clock".into());
        let next = self.tmp(format!("add i64 {clock}, 1"));
        writeln!(
            self.out,
            "  store i64 {next}, ptr %clock\n  store i64 {next}, ptr %stamp{id}"
        )
        .unwrap();
    }

    pub(super) fn end_storage(&mut self, locals: &[usize], next: usize) -> Result<(), String> {
        let unwinding = matches!(self.f.blocks[next].terminator, Terminator::ResumePanic);
        let mut emitted = false;
        for (_, group) in self.f.cleanup.groups(locals) {
            let owners: Vec<_> = self
                .owners
                .iter()
                .copied()
                .filter(|(id, _)| group.contains(id))
                .collect();
            if owners.is_empty() {
                continue;
            }
            emitted = true;
            self.serial += 1;
            let n = self.serial;
            writeln!(self.out, "  br label %select{n}\nselect{n}:").unwrap();
            let mut latest = "0".to_owned();
            let mut selected = "-1".to_owned();
            for (id, _) in &owners {
                let stamp = self.tmp(format!("load i64, ptr %stamp{id}"));
                let newer = self.tmp(format!("icmp ugt i64 {stamp}, {latest}"));
                selected = self.tmp(format!("select i1 {newer}, i64 {id}, i64 {selected}"));
                latest = self.tmp(format!("select i1 {newer}, i64 {stamp}, i64 {latest}"));
            }
            writeln!(self.out, "  switch i64 {selected}, label %done{n} [").unwrap();
            for (id, _) in &owners {
                writeln!(self.out, "    i64 {id}, label %drop{n}_{id}").unwrap();
            }
            self.out.push_str("  ]\n");
            for (id, drop) in owners {
                writeln!(self.out,"drop{n}_{id}:\n  store i64 0, ptr %stamp{id}\n  store i1 false, ptr %drop_fault\n  call i8 @clust.f{drop}(ptr %drop_fault, ptr %l{id})").unwrap();
                let failed = self.tmp("load i1, ptr %drop_fault".into());
                writeln!(
                    self.out,
                    "  br i1 {failed}, label %failed{n}, label %select{n}"
                )
                .unwrap();
            }
            writeln!(self.out, "failed{n}:").unwrap();
            if !unwinding {
                let pending = self.tmp("load i1, ptr %fault".into());
                writeln!(self.out,"  br i1 {pending}, label %abort{n}, label %pending{n}\npending{n}:\n  store i1 true, ptr %fault\n  br label %select{n}\nabort{n}:").unwrap();
            }
            writeln!(self.out, "  call void @abort()\n  unreachable\ndone{n}:").unwrap();
        }
        if emitted && !unwinding {
            let unwind = self.f.blocks.iter().position(|b| matches!(&b.terminator,
                Terminator::EndStorage {locals,next} if locals.len()==self.f.locals.len() && matches!(self.f.blocks[*next].terminator,Terminator::ResumePanic)))
                .ok_or("missing frame unwind cleanup")?;
            let failed = self.tmp("load i1, ptr %fault".into());
            writeln!(
                self.out,
                "  br i1 {failed}, label %b{unwind}, label %b{next}"
            )
            .unwrap();
        } else {
            writeln!(self.out, "  br label %b{next}").unwrap();
        }
        Ok(())
    }
}
