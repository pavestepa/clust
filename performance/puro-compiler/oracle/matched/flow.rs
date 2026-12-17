// Inspect provisional MIR before contract feedback. Each probe calls the
// matched compiler directly. Refuse operations outside the projection.
struct FlowBytes(Vec<u8>);

impl FlowBytes {
    fn number(&mut self, n: usize) {
        self.0.extend((n as u64).to_le_bytes());
    }
    fn text(&mut self, s: &str) {
        self.number(s.len());
        self.0.extend(s.as_bytes());
    }
    fn span(&mut self, s: Span) {
        self.number(s.source.0);
        self.number(s.start);
        self.number(s.end);
    }
    fn row(&mut self, tag: u8, value: FlowBytes) {
        self.0.push(tag);
        self.number(value.0.len());
        self.0.extend(value.0);
    }
    fn place(&mut self, p: &crate::mir::Place) {
        use crate::mir::Projection as P;
        self.0.push(2);
        self.number(p.local);
        self.number(p.projections.len());
        for v in &p.projections {
            let (kind, slot) = match v {
                P::Dereference => (1, 0),
                P::Field(i) => (2, *i),
                P::Variant(i) => (3, *i),
                P::Index(i) => (4, *i),
                P::ConstantIndex(i) => (5, *i as usize),
            };
            self.0.push(kind);
            self.number(slot);
        }
    }
    fn operand(&mut self, v: &crate::mir::Operand) {
        use crate::mir::Operand as O;
        match v {
            O::Address(p) => self.place(p),
            O::Local(id) => {
                self.0.push(1);
                self.number(*id);
            }
            O::Constant(value) => {
                self.0.push(3);
                let (ty, bits, name) = match value {
                    Value::Unit => (0, 0, String::new()),
                    Value::Bool(v) => (1, *v as u128, String::new()),
                    Value::Integer(v) => (2, v.bits(), String::new()),
                    Value::Str(v) => (3, 0, v.clone()),
                    Value::Char(v) => (4, 0, v.to_string()),
                    Value::Function(id) => (5, *id as u128, String::new()),
                    Value::F32(f) => (6, f.to_bits() as u128, String::new()),
                    Value::F64(f) => (7, f.to_bits() as u128, String::new()),
                    _ => panic!("unsupported MIR constant"),
                };
                self.0.push(ty);
                self.0.extend(bits.to_le_bytes());
                self.text(&name);
            }
        }
    }
    fn op(&mut self, v: &crate::mir::Operation, n: &records::Nominals, target: &Type) {
        use crate::mir::Operation as O;
        let (kind, slot, name) = match v {
            O::Use(_) => (1, 0, String::new()),
            O::Copy(_) => (2, 0, String::new()),
            O::Move(_) => (3, 0, String::new()),
            O::Borrow(_) => (4, 0, String::new()),
            O::Unary(op, _) => (5, 0, op.to_string()),
            O::Binary(op, _, _) => (6, 0, op.to_string()),
            O::Cast(_, ty) => (7, 0, type_name(ty, n)),
            O::Call(id, _) => (8, *id, String::new()),
            O::Aggregate(_) => (9, 0, String::new()),
            O::Enum(id, _) => (10, *id, String::new()),
            O::TagPlace(_) => (11, 0, String::new()),
            O::CapturePlace(_) => (12, 0, String::new()),
            O::Identity(..) => (13, 0, String::new()),
            O::AllocateClass(key) => {
                assert_eq!(key, &target.class_key());
                (14, 0, type_name(target, n))
            }
            O::CompleteClass(_) => (15, 0, String::new()),
            O::StorageView { contract, .. } => {
                assert_eq!(contract.origins.len(), 1);
                let origin = contract.origins.first().unwrap();
                assert!(origin.parameter == 0 && origin.path.is_empty());
                (16, access(Some(contract.access)) as usize, String::new())
            }
            O::StoreView(_) => (17, 0, String::new()),
            O::LoadView(_) => (18, 0, String::new()),
            O::Spawn(id, _) => (19, *id, String::new()),
            O::CallIndirect(_, _, contract) => (
                20,
                contract.async_effect as usize,
                callable_targets(contract),
            ),
            _ => panic!("unsupported MIR operation {v:?}"),
        };
        self.0.push(kind);
        self.number(slot);
        self.text(&name);
        match v {
            O::Use(x) | O::Cast(x, _) | O::Unary(_, x) | O::CompleteClass(x) => self.operand(x),
            O::Binary(_, x, y) => {
                self.operand(x);
                self.operand(y);
            }
            O::Copy(p)
            | O::Move(p)
            | O::Borrow(p)
            | O::TagPlace(p)
            | O::CapturePlace(p)
            | O::StoreView(p)
            | O::LoadView(p) => self.place(p),
            O::Identity(x, y) => {
                self.place(x);
                self.place(y);
            }
            O::Call(_, args)
            | O::Aggregate(args)
            | O::Enum(_, args)
            | O::Spawn(_, args)
            | O::StorageView {
                arguments: args, ..
            } => {
                for arg in args {
                    self.operand(arg);
                }
            }
            O::CallIndirect(callee, args, _) => {
                self.operand(callee);
                for argument in args {
                    self.operand(argument);
                }
            }
            O::AllocateClass(_) => {}
            _ => unreachable!(),
        }
    }
    fn program(p: &h::Program, n: &records::Nominals, phase: u8) -> Vec<u8> {
        let prune = phase != 10;
        let liveness = phase == 12;
        let initialization = phase == 13;
        use crate::mir::Terminator as T;
        let mut out = Self(vec![]);
        let mut mir = if prune {
            crate::mir::lower(p)
        } else {
            crate::mir::raw_lower(p)
        };
        if phase >= 14 {
            let mut write_failure = false;
            let result = crate::mir::returns::infer(&mir).and_then(|views| {
                let storage = if phase >= 15 {
                    crate::mir::returns::infer_storage(&mir, &views)?
                } else {
                    Vec::new()
                };
                let writes = if phase >= 17 {
                    // Freeze the typed graph for this comparison. The production
                    // pipeline also rechecks HIR when signatures change.
                    let mut attempts = 0;
                    loop {
                        let found = crate::mir::storage_writes::infer(&mir).map_err(|error| {
                            write_failure = true;
                            error
                        })?;
                        if phase == 17
                            || mir
                                .functions
                                .first()
                                .is_none_or(|f| f.storage_writes.as_ref() == &found)
                        {
                            break found;
                        }
                        attempts += 1;
                        if attempts == 64 {
                            return Err(crate::mir::returns::Error {
                                function: 0,
                                origin: None,
                                message: "result contracts did not converge",
                            });
                        }
                        let shared = std::sync::Arc::new(found);
                        for function in &mut mir.functions {
                            function.storage_writes = shared.clone();
                        }
                    }
                } else {
                    Vec::new()
                };
                Ok((views, storage, writes))
            });
            match result {
                Ok((views, storage, writes)) => {
                    for (id, (function, contract)) in mir.functions.iter().zip(views).enumerate() {
                        let mut row = Self(vec![]);
                        row.text(&function.name);
                        out.row(40, row);
                        if phase >= 17 {
                            for write in &writes[id] {
                                for origin in &write.origins {
                                    let mut row = Self(vec![]);
                                    for place in [&write.target, origin] {
                                        row.place(&crate::mir::Place {
                                            local: place.parameter,
                                            projections: place.path.clone(),
                                        });
                                    }
                                    out.row(50, row);
                                }
                            }
                            continue;
                        }
                        if phase >= 15 {
                            for component in &storage[id] {
                                for origin in &component.origins {
                                    let mut row = Self(vec![]);
                                    row.place(&crate::mir::Place {
                                        local: 0,
                                        projections: component.path.clone(),
                                    });
                                    row.place(&crate::mir::Place {
                                        local: origin.parameter,
                                        projections: origin.path.clone(),
                                    });
                                    out.row(49, row);
                                }
                            }
                            if phase == 15 {
                                continue;
                            }
                        }
                        let mut row = Self(vec![]);
                        if let Some(contract) = contract {
                            row.0.push(access(Some(contract.access)));
                            for origin in contract.origins {
                                row.place(&crate::mir::Place {
                                    local: origin.parameter,
                                    projections: origin.path,
                                });
                            }
                        } else {
                            row.0.push(0);
                        }
                        out.row(47, row);
                    }
                }
                Err(error) => {
                    let mut row = Self(vec![]);
                    row.number(error.function);
                    row.text(error.message);
                    if phase == 16 || phase == 18 {
                        row.span(p.functions[error.function].span);
                    }
                    if let Some(span) = error.origin {
                        row.span(span);
                    }
                    out.row(if write_failure { 51 } else { 48 }, row);
                }
            }
            return out.0;
        }
        for f in &mir.functions {
            let mut row = Self(vec![]);
            row.text(&f.name);
            if initialization {
                out.row(40, row);
                for (id, place) in crate::mir::dataflow::place_initialization_errors(f) {
                    let mut row = Self(vec![]);
                    row.number(id);
                    row.place(&place);
                    out.row(46, row);
                }
                continue;
            }
            if liveness {
                out.row(40, row);
                // Include implicit destructor reads recorded by the original
                // lowerer. Their bits are observable before contract feedback.
                let live = crate::mir::dataflow::liveness(f);
                let words = f.locals.len().div_ceil(64);
                for (id, block) in f.blocks.iter().enumerate() {
                    let retained = matches!(block.terminator, T::Evaluate { .. })
                        .then(|| crate::mir::suspension::retained(f, id, &live));
                    let mut row = Self(vec![]);
                    for word in 0..words {
                        for locals in [
                            Some(&live.live_in[id]),
                            Some(&live.live_out[id]),
                            retained.as_ref(),
                        ]
                        .into_iter()
                        .flatten()
                        {
                            let mut bits = 0usize;
                            for &slot in locals.range(word * 64..(word + 1) * 64) {
                                bits |= 1usize << (slot % 64);
                            }
                            row.number(bits);
                        }
                    }
                    out.row(45, row);
                }
                continue;
            }
            row.text(&type_name(&f.result, n));
            row.number(f.entry);
            row.number(f.parameters.len());
            for id in &f.parameters {
                row.number(*id);
            }
            out.row(40, row);
            for (id, parent) in f.cleanup.parents.iter().enumerate() {
                let mut row = Self(vec![f.cleanup.construction.contains(&id) as u8]);
                row.number(parent.map_or(0, |p| p + 1));
                out.row(41, row);
            }
            for (id, local) in f.locals.iter().enumerate() {
                let mut row = Self(vec![access(local.view) | (local.mutable as u8) << 2]);
                row.span(local.span);
                row.number(f.cleanup.owners[id]);
                row.number(f.cleanup.field_order.get(&id).map_or(0, |i| i + 1));
                row.text(&local.name);
                row.text(&type_name(&local.ty, n));
                out.row(42, row);
            }
            for b in &f.blocks {
                let mut row = Self(vec![]);
                row.span(b.span);
                let (kind, a, b_id) = match &b.terminator {
                    T::Unreachable => (0, 0, 0),
                    T::ResumePanic => (1, 0, 0),
                    T::Return(_) => (2, 0, 0),
                    T::Goto(next) => (3, *next, 0),
                    T::Branch { yes, no, .. } => (4, *yes, *no),
                    T::EndStorage { next, .. } => (5, *next, 0),
                    T::CheckPlace { next, unwind, .. } => (6, *next, *unwind),
                    T::Evaluate { next, unwind, .. } => (7, *next, *unwind),
                };
                row.0.push(kind);
                row.number(a);
                row.number(b_id);
                match &b.terminator {
                    T::Return(v) | T::Branch { condition: v, .. } => row.operand(v),
                    T::EndStorage { locals, .. } => {
                        for id in locals {
                            row.number(*id);
                        }
                    }
                    T::CheckPlace { place, .. } => row.place(place),
                    T::Evaluate {
                        operation,
                        destination,
                        ..
                    } => {
                        row.place(destination);
                        row.op(operation, n, &f.locals[destination.local].ty);
                    }
                    _ => {}
                }
                out.row(43, row);
            }
        }
        if prune && !liveness && !initialization {
            let effects = crate::mir::suspension::infer(&mir);
            for (f, effect) in mir.functions.iter().zip(effects) {
                let mut row = Self(vec![effect as u8]);
                for block in &f.blocks {
                    if let T::Evaluate { operation, .. } = &block.terminator {
                        if let Some(target) = crate::mir::suspension::callee(operation) {
                            row.number(target);
                        } else if let crate::mir::Operation::CallIndirect(_, _, contract) =
                            operation
                        {
                            for target in &contract.targets {
                                row.number(*target);
                            }
                        }
                    }
                }
                out.row(44, row);
            }
        }
        out.0
    }
}

pub fn flow(input: &a::Module, phase: u8) -> std::result::Result<Vec<u8>, Vec<Diagnostic>> {
    if phase == 20 {
        let p = check_clust(input)?;
        let mut out = FlowBytes(vec![]);
        for function in &p.functions {
            let mut row = FlowBytes(vec![]);
            row.text(&function.name);
            out.row(40, row);
            for write in &function.storage_writes {
                for origin in &write.origins {
                    let mut row = FlowBytes(vec![]);
                    for place in [&write.target, origin] {
                        row.place(&crate::mir::Place {
                            local: place.parameter,
                            projections: place.path.clone(),
                        });
                    }
                    out.row(50, row);
                }
            }
        }
        return Ok(out.0);
    }
    let outer = prepare_application(input).map_err(|e| vec![e])?;
    let inner = closures::prepare(&outer).map_err(|e| vec![e])?;
    let foreign = rust_adapters::prepare(&inner).map_err(|e| vec![e])?;
    let module = prepare_declarations(input).map_err(|e| vec![e])?;
    let consumed = Consuming::default();
    let mut contracts = ReturnContracts::default();
    for _ in 0..64 {
        match pipeline::flow_pass(phase, &module, &contracts, &consumed, &foreign, None)? {
            Ok(functions) => return Ok(functions),
            Err(next) => contracts = next,
        }
    }
    panic!("provisional type checker did not converge")
}
