//! Track initialized inline resources and lower lexical MIR cleanup groups.
use super::*;

pub(super) fn owners(
    program: &mir::Program,
    f: &Function,
    targets: &weak::Targets,
    glue: &mut glue::Glue,
) -> Result<Vec<(usize, usize)>, String> {
    let mut owners = Vec::new();
    for (id, l) in f.locals.iter().enumerate() {
        if l.view.is_some() {
            continue;
        }
        let target = if matches!(l.ty, Type::Class { .. }) {
            targets.get(&l.ty.class_key()).copied()
        } else {
            None
        };
        let drop = match target {
            Some(drop) => Some(drop),
            None => glue.drop_function(program, targets, &l.ty)?,
        };
        if let Some(drop) = drop {
            owners.push((id, drop));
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
                let supported = matches!(
                    operation,
                    Operation::Spawn(..)
                        | Operation::AllocateClass(_)
                        | Operation::Call(..)
                        | Operation::CallIndirect(..)
                        | Operation::CompleteClass(Operand::Local(_))
                        | Operation::Use(Operand::Local(_))
                        | Operation::Aggregate(_)
                        | Operation::Enum(..)
                        | Operation::Move(_)
                );
                let supported = supported
                    || (shared::payload(&f.locals[destination.local].ty).is_some()
                        && matches!(
                            operation,
                            Operation::Unary("shared_new", _) | Operation::Copy(_)
                        ));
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
            if !place.projections.is_empty() {
                self.forget_part(&place);
            } else if self.owners.iter().any(|(id, _)| *id == place.local) {
                writeln!(self.out, "  store i64 0, ptr %stamp{}", place.local).unwrap();
            }
        }
    }

    /// Records that a part of a value was moved out, so its owner's drop
    /// skips it.
    fn forget_part(&mut self, place: &mir::Place) {
        if let Some(index) = self
            .moved
            .get(&place.local)
            .and_then(|paths| paths.iter().position(|p| *p == place.projections))
        {
            let count = self.moved[&place.local].len();
            let slot = self.tmp(format!(
                "getelementptr [{count} x i8], ptr %moved{}, i64 0, i64 {index}",
                place.local
            ));
            writeln!(self.out, "  store i8 1, ptr {slot}").unwrap();
            return;
        }
        let Some((_, mask)) = self.moved_fields.iter().find(|(p, _)| p == place) else {
            return;
        };
        let (class, position, field, slot) =
            (mask.class.clone(), mask.position, mask.field, mask.slot);
        let Ok((_, pointer)) = self.place(place, 0) else {
            return;
        };
        let slot = self.mask_slot(&pointer, &class, position, slot);
        let bits = self.tmp(format!("load i64, ptr {slot}"));
        let cleared = self.tmp(format!("and i64 {bits}, {}", !(1u64 << field)));
        writeln!(self.out, "  store i64 {cleared}, ptr {slot}").unwrap();
    }

    /// The call that destroys owner `id`, passing its moved-part flags.
    pub(super) fn drop_owner(&self, id: usize, drop: usize, fault: &str) -> String {
        if self.moved.contains_key(&id) {
            format!("call i8 @clust.f{drop}(ptr {fault}, ptr %l{id}, ptr %moved{id})")
        } else {
            format!("call i8 @clust.f{drop}(ptr {fault}, ptr %l{id})")
        }
    }

    /// Runs a destructor while a panic is in flight and returns whether it
    /// failed. Glue functions abort on any part failure when the flag
    /// starts set, so they never report one.
    fn panicking_drop(&mut self, drop: usize, call: &str) -> String {
        if drop >= self.glue_start {
            writeln!(self.out, "  store i1 true, ptr %drop_fault\n  {call}").unwrap();
            "false".into()
        } else {
            writeln!(self.out, "  store i1 false, ptr %drop_fault\n  {call}").unwrap();
            self.tmp("load i1, ptr %drop_fault".into())
        }
    }

    /// A newly initialized owner holds all of its parts.
    fn reset_moved(&mut self, id: usize) {
        if let Some(paths) = self.moved.get(&id) {
            writeln!(
                self.out,
                "  store [{} x i8] zeroinitializer, ptr %moved{id}",
                paths.len()
            )
            .unwrap();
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
        let call = self.drop_owner(id, drop, "%fault");
        writeln!(self.out,"  br i1 {live}, label %replace{n}, label %assign{n}\nreplace{n}:\n  store i64 0, ptr %stamp{id}\n  {call}").unwrap();
        let failed = self.tmp("load i1, ptr %fault".into());
        if complete {
            writeln!(self.out,"  br i1 {failed}, label %discard{n}, label %assign{n}\ndiscard{n}:\n  store {ty} {value}, ptr %l{id}").unwrap();
            self.reset_moved(id);
            let call = self.drop_owner(id, drop, "%drop_fault");
            let second = self.panicking_drop(drop, &call);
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

    /// Stores into a projected place that owns resources. A live old value is
    /// dropped first. If that fails, the new value is dropped too, the place
    /// is left vacant and execution unwinds; a second failure aborts.
    pub(super) fn replace_field(
        &mut self,
        write: &glue::FieldWrite,
        ty: &str,
        value: &str,
        ptr: &str,
        element: Option<String>,
        unwind: usize,
    ) {
        self.serial += 1;
        let n = self.serial;
        let drop = write.drop;
        let mask = write.mask.as_ref().map(|mask| {
            (
                self.mask_slot(ptr, &mask.class, mask.position, mask.slot),
                1u64 << mask.field,
            )
        });
        if let Some((slot, bit)) = &mask {
            let bits = self.tmp(format!("load i64, ptr {slot}"));
            let set = self.tmp(format!("and i64 {bits}, {bit}"));
            let live = self.tmp(format!("icmp ne i64 {set}, 0"));
            writeln!(
                self.out,
                "  br i1 {live}, label %replace_field{n}, label %assign_field{n}\nreplace_field{n}:"
            )
            .unwrap();
            let cleared = self.tmp(format!("and i64 {bits}, {}", !bit));
            writeln!(self.out, "  store i64 {cleared}, ptr {slot}").unwrap();
        } else if let Some(slot) = &element {
            let flag = self.tmp(format!("load i8, ptr {slot}"));
            let live = self.tmp(format!("icmp eq i8 {flag}, 0"));
            writeln!(self.out, "  br i1 {live}, label %replace_field{n}, label %assign_field{n}\nreplace_field{n}:\n  store i8 1, ptr {slot}").unwrap();
        } else {
            writeln!(self.out, "  br label %replace_field{n}\nreplace_field{n}:").unwrap();
        }
        writeln!(self.out, "  call i8 @clust.f{drop}(ptr %fault, ptr {ptr})").unwrap();
        let failed = self.tmp("load i1, ptr %fault".into());
        writeln!(
            self.out,
            "  br i1 {failed}, label %discard_field{n}, label %assign_field{n}\ndiscard_field{n}:\n  store {ty} {value}, ptr {ptr}"
        )
        .unwrap();
        let second = self.panicking_drop(
            drop,
            &format!("call i8 @clust.f{drop}(ptr %drop_fault, ptr {ptr})"),
        );
        writeln!(
            self.out,
            "  br i1 {second}, label %double_field{n}, label %b{unwind}\ndouble_field{n}:\n  call void @abort()\n  unreachable\nassign_field{n}:\n  store {ty} {value}, ptr {ptr}"
        )
        .unwrap();
        if let Some((slot, bit)) = &mask {
            let bits = self.tmp(format!("load i64, ptr {slot}"));
            let set = self.tmp(format!("or i64 {bits}, {bit}"));
            writeln!(self.out, "  store i64 {set}, ptr {slot}").unwrap();
        }
        if let Some(slot) = element {
            writeln!(self.out, "  store i8 0, ptr {slot}").unwrap();
        }
        if let Some(field) = write.constructor {
            let clock = self.tmp("load i64, ptr %clock".into());
            let next = self.tmp(format!("add i64 {clock}, 1"));
            writeln!(
                self.out,
                "  store i64 {next}, ptr %clock\n  store i64 {next}, ptr %constructed{field}"
            )
            .unwrap();
        }
    }

    /// The mask of the object that holds the field at `pointer`.
    fn mask_slot(&mut self, pointer: &str, layout: &str, position: usize, slot: usize) -> String {
        let offset = self.tmp(format!(
            "ptrtoint ptr getelementptr ({layout}, ptr null, i32 0, i32 {position}) to i64"
        ));
        let back = self.tmp(format!("sub i64 0, {offset}"));
        let object = self.tmp(format!("getelementptr i8, ptr {pointer}, i64 {back}"));
        self.tmp(format!(
            "getelementptr {layout}, ptr {object}, i32 0, i32 {slot}"
        ))
    }

    /// A constructor that fails drops the fields it initialized, newest
    /// first, after its own locals; the object never becomes live.
    fn unwind_constructed(&mut self) -> Result<(), String> {
        if self.constructed.is_empty() {
            return Ok(());
        }
        let this = *self
            .f
            .parameters
            .first()
            .ok_or("constructor without this")?;
        self.serial += 1;
        let n = self.serial;
        writeln!(
            self.out,
            "  br label %constructed_select{n}\nconstructed_select{n}:"
        )
        .unwrap();
        let mut latest = "0".to_owned();
        let mut selected = "-1".to_owned();
        let fields = self.constructed.clone();
        for (field, ..) in &fields {
            let stamp = self.tmp(format!("load i64, ptr %constructed{field}"));
            let newer = self.tmp(format!("icmp ugt i64 {stamp}, {latest}"));
            selected = self.tmp(format!("select i1 {newer}, i64 {field}, i64 {selected}"));
            latest = self.tmp(format!("select i1 {newer}, i64 {stamp}, i64 {latest}"));
        }
        writeln!(
            self.out,
            "  switch i64 {selected}, label %constructed_done{n} ["
        )
        .unwrap();
        for (field, ..) in &fields {
            writeln!(
                self.out,
                "    i64 {field}, label %constructed_drop{n}_{field}"
            )
            .unwrap();
        }
        self.out.push_str("  ]\n");
        for (field, position, drop, class, slot) in &fields {
            writeln!(
                self.out,
                "constructed_drop{n}_{field}:\n  store i64 0, ptr %constructed{field}"
            )
            .unwrap();
            let (_, pointer) = self.place(
                &mir::Place {
                    local: this,
                    projections: vec![mir::Projection::Dereference, mir::Projection::Field(*field)],
                },
                0,
            )?;
            let mask = self.mask_slot(&pointer, class, *position, *slot);
            let bits = self.tmp(format!("load i64, ptr {mask}"));
            let set = self.tmp(format!("and i64 {bits}, {}", 1u64 << field));
            let live = self.tmp(format!("icmp ne i64 {set}, 0"));
            writeln!(
                self.out,
                "  br i1 {live}, label %constructed_live{n}_{field}, label %constructed_select{n}\nconstructed_live{n}_{field}:"
            )
            .unwrap();
            let cleared = self.tmp(format!("and i64 {bits}, {}", !(1u64 << field)));
            writeln!(self.out, "  store i64 {cleared}, ptr {mask}").unwrap();
            let failed = self.panicking_drop(
                *drop,
                &format!("call i8 @clust.f{drop}(ptr %drop_fault, ptr {pointer})"),
            );
            writeln!(
                self.out,
                "  br i1 {failed}, label %constructed_abort{n}, label %constructed_select{n}"
            )
            .unwrap();
        }
        writeln!(
            self.out,
            "constructed_abort{n}:\n  call void @abort()\n  unreachable\nconstructed_done{n}:"
        )
        .unwrap();
        Ok(())
    }

    pub(super) fn initialize(&mut self, id: usize) {
        self.reset_moved(id);
        let clock = self.tmp("load i64, ptr %clock".into());
        let next = self.tmp(format!("add i64 {clock}, 1"));
        writeln!(
            self.out,
            "  store i64 {next}, ptr %clock\n  store i64 {next}, ptr %stamp{id}"
        )
        .unwrap();
    }

    pub(super) fn end_storage(
        &mut self,
        locals: &[usize],
        next: usize,
        spare: Option<usize>,
    ) -> Result<(), String> {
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
                let call = self.drop_owner(id, drop, "%drop_fault");
                writeln!(self.out, "drop{n}_{id}:\n  store i64 0, ptr %stamp{id}").unwrap();
                if !unwinding && spare == Some(id) {
                    p8::save(self, id);
                    writeln!(self.out, "  br label %select{n}").unwrap();
                    continue;
                }
                let failed = if unwinding {
                    self.panicking_drop(drop, &call)
                } else {
                    writeln!(self.out, "  store i1 false, ptr %drop_fault\n  {call}").unwrap();
                    self.tmp("load i1, ptr %drop_fault".into())
                };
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
        if unwinding && locals.len() == self.f.locals.len() {
            self.unwind_constructed()?;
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
