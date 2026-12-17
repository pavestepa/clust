// Projection of the typed tree before contract inference. Reject every
// unsupported node in the adapter instead of skipping its operands.
pub struct TypedNode {
    pub kind: u8,
    pub flags: u8,
    pub span: Span,
    pub slot: usize,
    pub bits: u128,
    pub name: String,
    pub ty: String,
    pub children: Vec<TypedNode>,
}

fn access(mode: Option<crate::mir::loans::Access>) -> u8 {
    match mode {
        None => 0,
        Some(crate::mir::loans::Access::Readonly) => 1,
        Some(crate::mir::loans::Access::Mutable) => 2,
    }
}

impl TypedNode {
    fn new(kind: u8, span: Span) -> Self {
        Self {
            kind,
            span,
            flags: 0,
            slot: 0,
            bits: 0,
            name: String::new(),
            ty: String::new(),
            children: vec![],
        }
    }

    fn expr(e: &h::Expr, n: &records::Nominals) -> Self {
        use h::ExprKind as K;
        let mut v = Self::new(0, e.span);
        v.ty = type_name(&e.ty, n);
        let mut push = |e| v.children.push(Self::expr(e, n));
        v.kind = match &e.kind {
            K::Value(value) => {
                match value {
                    Value::Integer(i) => v.bits = i.bits(),
                    Value::Bool(b) => v.bits = *b as u128,
                    Value::Str(s) => v.name = s.clone(),
                    Value::Char(c) => v.name = c.to_string(),
                    Value::Function(id) => v.bits = *id as u128,
                    Value::F32(f) => v.bits = f.to_bits() as u128,
                    Value::F64(f) => v.bits = f.to_bits() as u128,
                    Value::Unit => {}
                    other => panic!("unsupported value {other:?}"),
                }
                10
            }
            K::Local(i) | K::View(i) => {
                v.slot = *i;
                if matches!(e.kind, K::Local(_)) {
                    11
                } else {
                    12
                }
            }
            K::Unary(op, x) => {
                v.name = op.to_string();
                push(x);
                13
            }
            K::Binary(op, x, y) => {
                v.name = op.to_string();
                push(x);
                push(y);
                14
            }
            K::CallIndirect(callee, args, contract) => {
                v.name = callable_targets(contract);
                v.slot = contract.async_effect as usize;
                push(callee);
                for argument in args {
                    push(argument);
                }
                38
            }
            K::Call(id, args) => {
                v.slot = *id;
                for arg in args {
                    push(arg)
                }
                15
            }
            K::New {
                constructor,
                arguments,
            } => {
                v.slot = *constructor;
                for arg in arguments {
                    push(arg)
                }
                27
            }
            K::Enum { variant, fields } => {
                v.slot = *variant;
                for arg in fields {
                    push(arg)
                }
                28
            }
            K::Take(value) => {
                push(value);
                29
            }
            K::StoreView(value) => {
                push(value);
                30
            }
            K::StoredView(value) => {
                push(value);
                31
            }
            K::Payload(value, index) => {
                v.slot = *index;
                push(value);
                32
            }
            K::Tag(value) => {
                push(value);
                33
            }
            K::Identity(a, b) => {
                push(a);
                push(b);
                34
            }
            K::Match(arms) => {
                for arm in arms {
                    let mut a = Self::new(36, arm.condition.span);
                    a.flags = arm.guard.is_some() as u8;
                    a.slot = arm.guard_bindings.len();
                    a.bits = arm.bindings.len() as u128;
                    a.children.push(Self::expr(&arm.condition, n));
                    Self::statements(&arm.guard_bindings, a.span, n, &mut a.children);
                    if let Some(g) = &arm.guard {
                        a.children.push(Self::expr(g, n));
                    }
                    Self::statements(&arm.bindings, a.span, n, &mut a.children);
                    a.children.push(Self::block(&arm.body, n));
                    v.children.push(a);
                }
                35
            }
            K::Block(b) => {
                v.children.push(Self::block(b, n));
                16
            }
            K::Borrow { local, place } => {
                v.slot = *local;
                push(place);
                17
            }
            K::ArgumentView { place, access: a } => {
                v.flags = access(Some(*a));
                push(place);
                18
            }
            K::If { condition, yes, no } => {
                push(condition);
                v.children.push(Self::block(yes, n));
                if let Some(b) = no {
                    v.children.push(Self::block(b, n));
                }
                19
            }
            K::While { condition, body } => {
                push(condition);
                v.children.push(Self::block(body, n));
                20
            }
            K::Assign {
                place,
                operator,
                value,
            } => {
                v.name = operator.to_string();
                push(place);
                push(value);
                21
            }
            K::Cast(x) => {
                push(x);
                22
            }
            K::Tuple(args) | K::Array(args) => {
                for arg in args {
                    push(arg)
                }
                if matches!(e.kind, K::Tuple(_)) {
                    23
                } else {
                    24
                }
            }
            K::Field(x, i) => {
                v.slot = *i;
                push(x);
                25
            }
            K::Index(x, y) => {
                push(x);
                push(y);
                26
            }
            _ => panic!("unsupported HIR expression {:?}", e.kind),
        };
        v
    }

    fn block(b: &h::Block, n: &records::Nominals) -> Self {
        let mut node = Self::new(3, b.span);
        node.ty = type_name(&b.result, n);
        node.flags = b.diverges as u8;
        // Preserve the cleanup order independently of lexical storage.
        for &id in &b.construction {
            let mut field = Self::new(37, b.span);
            field.slot = id;
            node.children.push(field);
        }
        for &id in &b.storage {
            let mut local = Self::new(4, b.span);
            local.slot = id;
            node.children.push(local);
        }
        Self::statements(&b.statements, b.span, n, &mut node.children);
        node
    }

    fn statements(
        statements: &[h::Statement],
        span: Span,
        n: &records::Nominals,
        output: &mut Vec<TypedNode>,
    ) {
        use h::Statement as S;
        for stmt in statements {
            let mut v = Self::new(0, span);
            let mut push = |x| v.children.push(Self::expr(x, n));
            v.kind = match stmt {
                S::Initialize(id, x) => {
                    v.slot = *id;
                    push(x);
                    5
                }
                S::Evaluate(x) => {
                    push(x);
                    6
                }
                S::Return(x) => {
                    if let Some(x) = x {
                        push(x)
                    }
                    7
                }
                S::Break => 8,
                S::Continue => 9,
            };
            output.push(v);
        }
    }

    fn function(f: &h::Function, n: &records::Nominals) -> Self {
        let mut v = Self::new(1, f.span);
        v.ty = type_name(&f.result, n);
        v.name = f.name.clone();
        v.flags = f.async_effect as u8;
        v.slot = f.parameters.len();
        for (i, l) in f.locals.iter().enumerate() {
            let mut local = Self::new(2, l.span);
            local.name = l.name.clone();
            local.ty = type_name(&l.ty, n);
            local.flags = access(l.view) | (l.mutable as u8) << 2;
            local.slot = f
                .parameters
                .iter()
                .position(|&id| id == i)
                .map_or(0, |p| p + 1);
            v.children.push(local);
        }
        v.children.push(Self::block(&f.body, n));
        v
    }
}

pub fn bodies(input: &a::Module) -> std::result::Result<Vec<TypedNode>, Vec<Diagnostic>> {
    let outer = prepare_application(input).map_err(|e| vec![e])?;
    let inner = closures::prepare(&outer).map_err(|e| vec![e])?;
    let foreign = rust_adapters::prepare(&inner).map_err(|e| vec![e])?;
    let module = prepare_declarations(input).map_err(|e| vec![e])?;
    let consumed = Consuming::default();
    let mut contracts = ReturnContracts::default();
    for _ in 0..64 {
        match pipeline::body_pass(&module, &contracts, &consumed, &foreign, None)? {
            Ok(functions) => return Ok(functions),
            Err(next) => contracts = next,
        }
    }
    panic!("provisional type checker did not converge")
}

// The provisional call graph has no returned-loan feedback yet. A later
// contract must be encoded explicitly before these projections can use it.
fn callable_targets(contract: &h::CallContract) -> String {
    assert!(
        contract.view.is_none() && contract.storage.is_empty() && contract.writes.is_empty(),
        "unsupported indirect feedback in provisional graph"
    );
    contract
        .targets
        .iter()
        .map(usize::to_string)
        .collect::<Vec<_>>()
        .join(",")
}
