//! Destruction glue for values whose parts own resources. A glue function has
//! the signature of a destructor, `i8 (ptr fault, ptr value)`, and follows
//! `mir::drop_plan`: the type's own destructor first, then fields in
//! declaration order, array elements in index order and the active enum
//! payload. The first failure is recorded in `fault` and cleanup continues;
//! a second failure aborts, as in the interpreters.
use super::*;
use std::collections::BTreeMap;

pub(super) struct Glue {
    /// Ids from here on are glue functions. They share the caller's fault
    /// flag: a part failure sets it, or aborts if it was already set, so a
    /// caller that is already unwinding passes it set.
    pub(super) start: usize,
    next: usize,
    ids: BTreeMap<String, Option<usize>>,
    // A destructor can be reachable only through fields or a vector element.
    pub(super) required: Vec<usize>,
    adapters: BTreeMap<usize, usize>,
    pub(super) bodies: String,
}

impl Glue {
    pub(super) fn new(program: &mir::Program, targets: &weak::Targets) -> Self {
        Self {
            // Weak targets take the ids right after the program's functions.
            start: program.functions.len() + targets.len(),
            next: program.functions.len() + targets.len(),
            ids: BTreeMap::new(),
            required: Vec::new(),
            adapters: BTreeMap::new(),
            bodies: String::new(),
        }
    }

    /// The function that destroys a complete value of `ty`, if it owns
    /// anything. A class or record whose fields own nothing uses its own
    /// destructor directly.
    pub(super) fn drop_function(
        &mut self,
        program: &mir::Program,
        targets: &weak::Targets,
        ty: &Type,
    ) -> Result<Option<usize>, String> {
        let key = format!("{ty:?}");
        if let Some(id) = self.ids.get(&key) {
            return Ok(*id);
        }
        // Reserve the entry first so recursive types fail instead of looping.
        self.ids.insert(key.clone(), None);
        if let Some(drop) = program.destructors.entry(ty) {
            self.required.push(drop);
        }
        let id = self.build(program, targets, ty)?;
        self.ids.insert(key, id);
        Ok(id)
    }

    /// Vector loops share a pending fault across elements. Adapt a standalone
    /// user destructor to the same convention as aggregate glue, once per id.
    pub(super) fn element_drop(
        &mut self,
        program: &mir::Program,
        targets: &weak::Targets,
        ty: &Type,
    ) -> Result<Option<usize>, String> {
        let Some(drop) = self.drop_function(program, targets, ty)? else {
            return Ok(None);
        };
        if drop >= self.start {
            return Ok(Some(drop));
        }
        if let Some(&id) = self.adapters.get(&drop) {
            return Ok(Some(id));
        }
        let id = self.next;
        self.next += 1;
        self.emit(id, &llvm_type(ty)?, Some(drop), &[]);
        self.adapters.insert(drop, id);
        Ok(Some(id))
    }

    /// The liveness mask of a class whose fields own resources. Bit `k` is
    /// set while field `k` holds a value that must be dropped. A weak target
    /// keeps its fields and mask in the heap payload behind its header.
    pub(super) fn mask(
        &mut self,
        program: &mir::Program,
        targets: &weak::Targets,
        ty: &Type,
    ) -> Result<Option<Layout>, String> {
        if !matches!(ty, Type::Class { .. }) || string::is_string(ty) || vector::is_vector(ty) {
            return Ok(None);
        }
        let fields = &program.classes[&ty.class_key()].fields;
        let mut owning = false;
        for field in fields {
            owning |= self.drop_function(program, targets, &field.ty)?.is_some();
        }
        if owning && fields.len() > 64 {
            return Err("a class with more than 64 fields needs a wider liveness mask".into());
        }
        if !owning {
            return Ok(None);
        }
        let weak = targets.contains_key(&ty.class_key());
        let offset = usize::from(weak);
        Ok(Some(Layout {
            ty: if weak {
                format!("{}.payload", llvm_type(ty)?)
            } else {
                llvm_type(ty)?
            },
            offset,
            slot: fields.len() + offset,
        }))
    }

    /// Drops the owning fields of a weak target's payload after its own
    /// destructor; the payload pointer is passed as the value.
    pub(super) fn weak_fields(
        &mut self,
        program: &mir::Program,
        targets: &weak::Targets,
        ty: &Type,
    ) -> Result<Option<usize>, String> {
        let Some(layout) = self.mask(program, targets, ty)? else {
            return Ok(None);
        };
        let mut parts = Vec::new();
        let fields = &program.classes[&ty.class_key()].fields;
        for (index, field) in fields.iter().enumerate() {
            if let Some(drop) = self.drop_function(program, targets, &field.ty)? {
                parts.push(Part::Masked {
                    position: index + layout.offset,
                    bit: index,
                    slot: layout.slot,
                    drop,
                });
            }
        }
        let id = self.next;
        self.next += 1;
        self.emit(id, &layout.ty, None, &parts);
        Ok(Some(id))
    }

    /// A store into a projected place whose old value must be dropped.
    pub(super) fn field_write(
        &mut self,
        program: &mir::Program,
        targets: &weak::Targets,
        f: &Function,
        destination: &mir::Place,
    ) -> Result<Option<FieldWrite>, String> {
        if destination.projections.is_empty() {
            return Ok(None);
        }
        let Some(ty) = mir::verify::place_type(f, destination) else {
            return Ok(None);
        };
        let Some(drop) = self.drop_function(program, targets, &ty)? else {
            return Ok(None);
        };
        let place = root_place(f, destination);
        let mut mask = None;
        let mut constructor = None;
        if let Some((mir::Projection::Field(index), parent)) = place.projections.split_last() {
            let parent = mir::Place {
                local: place.local,
                projections: parent.to_vec(),
            };
            if let Some(parent_ty) = mir::verify::place_type(f, &parent) {
                if let Some(layout) = self.mask(program, targets, &parent_ty)? {
                    mask = Some(Mask {
                        class: layout.ty,
                        position: index + layout.offset,
                        field: *index,
                        slot: layout.slot,
                    });
                    if f.name.contains(".$init")
                        && f.parameters.first() == Some(&place.local)
                        && parent.projections == [mir::Projection::Dereference]
                    {
                        constructor = Some(*index);
                    }
                }
            }
        }
        Ok(Some(FieldWrite {
            element_flag: None,
            drop,
            mask,
            constructor,
        }))
    }

    /// Destroys a value of `ty` some of whose parts may have been moved out.
    /// The function takes a third argument, one byte per path in `paths`,
    /// nonzero once that part has been moved out.
    pub(super) fn partial(
        &mut self,
        program: &mir::Program,
        targets: &weak::Targets,
        ty: &Type,
        paths: &[Vec<mir::Projection>],
    ) -> Result<usize, String> {
        let id = self.next;
        self.next += 1;
        let mut walk = Walk {
            out: format!(
                "define internal i8 @clust.f{id}(ptr %fault, ptr %v, ptr %moved) {{\nentry:\n  %part_fault = alloca i1\n"
            ),
            serial: 0,
            start: self.start,
        };
        self.walk(
            program,
            targets,
            &mut walk,
            ty,
            "%v",
            &mut Vec::new(),
            paths,
        )?;
        walk.out
            .push_str("  ret i8 0\nabort:\n  call void @abort()\n  unreachable\n}\n");
        self.bodies.push_str(&walk.out);
        Ok(id)
    }

    #[allow(clippy::too_many_arguments)]
    fn walk(
        &mut self,
        program: &mir::Program,
        targets: &weak::Targets,
        walk: &mut Walk,
        ty: &Type,
        pointer: &str,
        prefix: &mut Vec<mir::Projection>,
        paths: &[Vec<mir::Projection>],
    ) -> Result<(), String> {
        let relevant: Vec<_> = paths
            .iter()
            .enumerate()
            .filter(|(_, path)| path.starts_with(prefix))
            .collect();
        if relevant.is_empty() {
            if let Some(drop) = self.drop_function(program, targets, ty)? {
                walk.call(drop, pointer);
            }
            return Ok(());
        }
        walk.serial += 1;
        let n = walk.serial;
        if let Some((index, _)) = relevant.iter().find(|(_, path)| path.len() == prefix.len()) {
            writeln!(
                walk.out,
                "  %moved_slot{n} = getelementptr i8, ptr %moved, i64 {index}\n  %moved_flag{n} = load i8, ptr %moved_slot{n}\n  %present{n} = icmp eq i8 %moved_flag{n}, 0\n  br i1 %present{n}, label %present_part{n}, label %absent_part{n}\npresent_part{n}:"
            )
            .unwrap();
            if relevant.len() == 1 {
                if let Some(drop) = self.drop_function(program, targets, ty)? {
                    walk.call(drop, pointer);
                }
                writeln!(walk.out, "  br label %absent_part{n}\nabsent_part{n}:").unwrap();
                return Ok(());
            }
        }
        let layout = llvm_type(ty)?;
        let mut parts = |this: &mut Self,
                         walk: &mut Walk,
                         fields: Vec<(mir::Projection, Type, String)>|
         -> Result<(), String> {
            for (projection, field, pointer) in fields {
                prefix.push(projection);
                this.walk(program, targets, walk, &field, &pointer, prefix, paths)?;
                prefix.pop();
            }
            Ok(())
        };
        match ty {
            Type::Tuple(fields) => {
                let mut list = Vec::new();
                for (index, field) in fields.iter().enumerate() {
                    walk.serial += 1;
                    let p = format!("%part{}", walk.serial);
                    writeln!(
                        walk.out,
                        "  {p} = getelementptr {layout}, ptr {pointer}, i32 0, i32 {index}"
                    )
                    .unwrap();
                    list.push((mir::Projection::Field(index), field.clone(), p));
                }
                parts(self, walk, list)?;
            }
            Type::Record { fields, .. } if program.destructors.entry(ty).is_none() => {
                let mut list = Vec::new();
                for (index, field) in fields.iter().enumerate() {
                    walk.serial += 1;
                    let p = format!("%part{}", walk.serial);
                    writeln!(
                        walk.out,
                        "  {p} = getelementptr {layout}, ptr {pointer}, i32 0, i32 {index}"
                    )
                    .unwrap();
                    list.push((mir::Projection::Field(index), field.ty.clone(), p));
                }
                parts(self, walk, list)?;
            }
            Type::Array(element, count) if *count <= 64 => {
                let mut list = Vec::new();
                for index in 0..*count {
                    walk.serial += 1;
                    let p = format!("%part{}", walk.serial);
                    writeln!(
                        walk.out,
                        "  {p} = getelementptr {layout}, ptr {pointer}, i64 0, i64 {index}"
                    )
                    .unwrap();
                    list.push((
                        mir::Projection::ConstantIndex(index),
                        (**element).clone(),
                        p,
                    ));
                }
                parts(self, walk, list)?;
            }
            Type::Enum { variants, .. } => {
                walk.serial += 1;
                let m = walk.serial;
                writeln!(
                    walk.out,
                    "  %tag_slot{m} = getelementptr {layout}, ptr {pointer}, i32 0, i32 0\n  %tag{m} = load i32, ptr %tag_slot{m}\n  switch i32 %tag{m}, label %variants_done{m} ["
                )
                .unwrap();
                for index in 0..variants.len() {
                    writeln!(walk.out, "    i32 {index}, label %variant{m}_{index}").unwrap();
                }
                walk.out.push_str("  ]\n");
                for (index, variant) in variants.iter().enumerate() {
                    writeln!(
                        walk.out,
                        "variant{m}_{index}:\n  %payload{m}_{index} = getelementptr {layout}, ptr {pointer}, i32 0, i32 {}",
                        index + 1
                    )
                    .unwrap();
                    parts(
                        self,
                        walk,
                        vec![(
                            mir::Projection::Variant(index),
                            Type::Tuple(variant.fields.clone()),
                            format!("%payload{m}_{index}"),
                        )],
                    )?;
                    writeln!(walk.out, "  br label %variants_done{m}").unwrap();
                }
                writeln!(walk.out, "variants_done{m}:").unwrap();
            }
            _ => {
                return Err(format!(
                    "moving a part out of {ty:?} needs drop flags for it"
                ))
            }
        }
        if relevant.iter().any(|(_, path)| path.len() == prefix.len()) {
            writeln!(walk.out, "  br label %absent_part{n}\nabsent_part{n}:").unwrap();
        }
        Ok(())
    }

    fn build(
        &mut self,
        program: &mir::Program,
        targets: &weak::Targets,
        ty: &Type,
    ) -> Result<Option<usize>, String> {
        if matches!(ty, Type::Class { .. }) && targets.contains_key(&ty.class_key()) {
            return Ok(targets.get(&ty.class_key()).copied());
        }
        if string::is_string(ty) || vector::is_vector(ty) {
            // The owned buffer is one destructor boundary. As in storage_drop_range,
            // it finishes the prefix before reporting its first failure to the caller.
            return Ok(program.destructors.entry(ty));
        }
        if shared::payload(ty).is_some() {
            let id = self.next;
            self.next += 1;
            self.bodies.push_str(&format!("define internal i8 @clust.f{id}(ptr %fault, ptr %slot) {{\n  call void @clust_shared_drop_v1(ptr %slot)\n  ret i8 0\n}}\n"));
            return Ok(Some(id));
        }
        let own = program.destructors.entry(ty);
        let mut parts = Vec::new();
        match ty {
            Type::Class { .. } => {
                let fields = &program.classes[&ty.class_key()].fields;
                for (index, field) in fields.iter().enumerate() {
                    if let Some(drop) = self.drop_function(program, targets, &field.ty)? {
                        if fields.len() > u64::BITS as usize {
                            return Err(
                                "a class with more than 64 fields needs a wider liveness mask"
                                    .into(),
                            );
                        }
                        parts.push(Part::Masked {
                            position: index,
                            bit: index,
                            slot: fields.len(),
                            drop,
                        });
                    }
                }
            }
            Type::Record { fields, .. } => {
                for (index, field) in fields.iter().enumerate() {
                    if let Some(drop) = self.drop_function(program, targets, &field.ty)? {
                        parts.push(Part::Field(index, drop));
                    }
                }
            }
            Type::Tuple(fields) => {
                for (index, field) in fields.iter().enumerate() {
                    if let Some(drop) = self.drop_function(program, targets, field)? {
                        parts.push(Part::Field(index, drop));
                    }
                }
            }
            Type::Array(element, count) if *count > 0 => {
                if let Some(drop) = self.drop_function(program, targets, element)? {
                    parts.push(Part::Elements(*count, drop));
                }
            }
            Type::Enum { variants, .. } => {
                let mut cases = Vec::new();
                for (index, variant) in variants.iter().enumerate() {
                    let payload = Type::Tuple(variant.fields.clone());
                    if let Some(drop) = self.drop_function(program, targets, &payload)? {
                        cases.push((index, drop));
                    }
                }
                if !cases.is_empty() {
                    parts.push(Part::Variants(cases));
                }
            }

            Type::Task(_) => {
                let id = self.next;
                self.next += 1;
                self.bodies.push_str(&format!("define internal i8 @clust.f{id}(ptr %fault, ptr %slot) {{\n  call void @clust_task_drop_v1(ptr %slot)\n  ret i8 0\n}}\n"));
                return Ok(Some(id));
            }
            _ => {}
        }
        if parts.is_empty() {
            return Ok(own);
        }
        let id = self.next;
        self.next += 1;
        self.emit(id, &llvm_type(ty)?, own, &parts);
        Ok(Some(id))
    }

    fn emit(&mut self, id: usize, layout: &str, own: Option<usize>, parts: &[Part]) {
        let mut out = format!(
            "define internal i8 @clust.f{id}(ptr %fault, ptr %v) {{\nentry:\n  %part_fault = alloca i1\n"
        );
        let mut serial = 0;
        let start = self.start;
        let mut call = |out: &mut String, drop: usize, pointer: &str| {
            if drop >= start {
                writeln!(out, "  call i8 @clust.f{drop}(ptr %fault, ptr {pointer})").unwrap();
                return;
            }
            serial += 1;
            let n = serial;
            writeln!(
                out,
                "  store i1 false, ptr %part_fault\n  call i8 @clust.f{drop}(ptr %part_fault, ptr {pointer})\n  %failed{n} = load i1, ptr %part_fault\n  br i1 %failed{n}, label %record{n}, label %next{n}\nrecord{n}:\n  %pending{n} = load i1, ptr %fault\n  br i1 %pending{n}, label %abort, label %first{n}\nfirst{n}:\n  store i1 true, ptr %fault\n  br label %next{n}\nnext{n}:"
            )
            .unwrap();
        };
        if let Some(drop) = own {
            call(&mut out, drop, "%v");
        }
        for (k, part) in parts.iter().enumerate() {
            match part {
                Part::Field(index, drop) => {
                    writeln!(
                        out,
                        "  %field{k} = getelementptr {layout}, ptr %v, i32 0, i32 {index}"
                    )
                    .unwrap();
                    call(&mut out, *drop, &format!("%field{k}"));
                }
                Part::Masked {
                    position,
                    bit,
                    slot,
                    drop,
                } => {
                    writeln!(
                        out,
                        "  %mask_slot{k} = getelementptr {layout}, ptr %v, i32 0, i32 {slot}\n  %mask{k} = load i64, ptr %mask_slot{k}\n  %bit{k} = and i64 %mask{k}, {}\n  %live{k} = icmp ne i64 %bit{k}, 0\n  br i1 %live{k}, label %live_field{k}, label %after{k}\nlive_field{k}:\n  %field{k} = getelementptr {layout}, ptr %v, i32 0, i32 {position}",
                        1u64 << bit
                    )
                    .unwrap();
                    call(&mut out, *drop, &format!("%field{k}"));
                    writeln!(out, "  br label %after{k}\nafter{k}:").unwrap();
                }
                Part::Elements(count, drop) => {
                    writeln!(
                        out,
                        "  br label %before{k}\nbefore{k}:\n  br label %loop{k}\nloop{k}:\n  %index{k} = phi i64 [ 0, %before{k} ], [ %step{k}, %continue{k} ]"
                    )
                    .unwrap();
                    writeln!(
                        out,
                        "  %element{k} = getelementptr {layout}, ptr %v, i64 0, i64 %index{k}"
                    )
                    .unwrap();
                    call(&mut out, *drop, &format!("%element{k}"));
                    writeln!(
                        out,
                        "  br label %continue{k}\ncontinue{k}:\n  %step{k} = add i64 %index{k}, 1\n  %more{k} = icmp ult i64 %step{k}, {count}\n  br i1 %more{k}, label %loop{k}, label %after{k}\nafter{k}:"
                    )
                    .unwrap();
                }
                Part::Variants(cases) => {
                    writeln!(
                        out,
                        "  %tag_slot{k} = getelementptr {layout}, ptr %v, i32 0, i32 0\n  %tag{k} = load i32, ptr %tag_slot{k}\n  switch i32 %tag{k}, label %after{k} ["
                    )
                    .unwrap();
                    for (variant, _) in cases {
                        writeln!(out, "    i32 {variant}, label %variant{k}_{variant}").unwrap();
                    }
                    out.push_str("  ]\n");
                    for (variant, drop) in cases {
                        writeln!(
                            out,
                            "variant{k}_{variant}:\n  %payload{k}_{variant} = getelementptr {layout}, ptr %v, i32 0, i32 {}",
                            variant + 1
                        )
                        .unwrap();
                        call(&mut out, *drop, &format!("%payload{k}_{variant}"));
                        writeln!(out, "  br label %after{k}").unwrap();
                    }
                    writeln!(out, "after{k}:").unwrap();
                }
            }
        }
        out.push_str("  ret i8 0\nabort:\n  call void @abort()\n  unreachable\n}\n");
        self.bodies.push_str(&out);
    }
}

enum Part {
    Field(usize, usize),
    /// A class field at `position` whose liveness is `bit` of the mask in
    /// field `slot`.
    Masked {
        position: usize,
        bit: usize,
        slot: usize,
        drop: usize,
    },
    Elements(u64, usize),
    Variants(Vec<(usize, usize)>),
}

pub(super) struct Layout {
    pub(super) ty: String,
    /// Fields start after this many header slots.
    pub(super) offset: usize,
    pub(super) slot: usize,
}

pub(super) struct Mask {
    pub(super) class: String,
    pub(super) position: usize,
    pub(super) field: usize,
    pub(super) slot: usize,
}

#[derive(Clone, Copy)]
pub(super) enum FlagIndex {
    Constant(usize),
    Local(usize),
}

pub(super) struct FieldWrite {
    pub(super) element_flag: Option<(usize, FlagIndex)>,
    pub(super) drop: usize,
    pub(super) mask: Option<Mask>,
    /// The field of `this` a constructor initializes.
    pub(super) constructor: Option<usize>,
}

/// Static paths that the partial destructor can follow through inline aggregates.
pub(super) fn static_element_path(mut ty: &Type, path: &[mir::Projection]) -> bool {
    for step in path {
        ty = match (ty, step) {
            (Type::Array(element, count), mir::Projection::ConstantIndex(index))
                if index < count && *count <= 64 =>
            {
                element
            }
            (Type::Tuple(fields), mir::Projection::Field(index)) => {
                let Some(field) = fields.get(*index) else {
                    return false;
                };
                field
            }
            _ => return false,
        };
    }
    !path.is_empty()
}

/// Follows views defined once by a borrow or place capture back to the place
/// they denote, so `v.*` with `v = &this.*.f` becomes `this.*.f`.
pub(super) fn root_place(f: &Function, place: &mir::Place) -> mir::Place {
    let mut place = place.clone();
    for _ in 0..16 {
        if f.locals[place.local].view.is_none()
            || place.projections.first() != Some(&mir::Projection::Dereference)
        {
            break;
        }
        let definitions: Vec<_> = f
            .blocks
            .iter()
            .filter_map(|b| match &b.terminator {
                Terminator::Evaluate {
                    operation: Operation::Borrow(source) | Operation::CapturePlace(source),
                    destination,
                    ..
                } if destination.local == place.local && destination.projections.is_empty() => {
                    Some(source)
                }
                _ => None,
            })
            .collect();
        let [source] = definitions.as_slice() else {
            break;
        };
        let mut projections = source.projections.clone();
        projections.extend(place.projections[1..].iter().cloned());
        place = mir::Place {
            local: source.local,
            projections,
        };
    }
    place
}

struct Walk {
    out: String,
    serial: usize,
    start: usize,
}

impl Walk {
    /// Calls a destructor; the first failure is recorded and cleanup goes
    /// on, a second one aborts.
    fn call(&mut self, drop: usize, pointer: &str) {
        if drop >= self.start {
            writeln!(
                self.out,
                "  call i8 @clust.f{drop}(ptr %fault, ptr {pointer})"
            )
            .unwrap();
            return;
        }
        self.serial += 1;
        let n = self.serial;
        writeln!(
            self.out,
            "  store i1 false, ptr %part_fault\n  call i8 @clust.f{drop}(ptr %part_fault, ptr {pointer})\n  %failed{n} = load i1, ptr %part_fault\n  br i1 %failed{n}, label %record{n}, label %next{n}\nrecord{n}:\n  %pending{n} = load i1, ptr %fault\n  br i1 %pending{n}, label %abort, label %first{n}\nfirst{n}:\n  store i1 true, ptr %fault\n  br label %next{n}\nnext{n}:"
        )
        .unwrap();
    }
}
