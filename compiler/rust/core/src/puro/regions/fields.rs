//! Access paths through a graph of checked aliases. An edge changes the
//! prefix or forwards it to a formal. Cycles at the same prefix cost one visit.
//! Every unmodeled use, including publication and identity, pins the owner.
mod writes;
use super::*;
use crate::hir::Classes;
use crate::mir::{loans::Access, Place, Projection};
use std::collections::BTreeSet;
pub(crate) use writes::WriteBack;

const MAX_LEAVES: usize = 32;
const MAX_DEPTH: usize = 8;
const MAX_EDGES: usize = 1024;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Leaf {
    pub path: Vec<usize>,
    pub ty: I,
}

impl Leaf {
    pub(crate) fn bytes(&self) -> usize {
        self.ty.bits() as usize / 8
    }
}

// Traverse a finite inline payload only. Dynamic topology (for instance
// repeated or cyclic node indices) is data, never an instruction to recurse.
pub(crate) fn leaves(ty: &Type, classes: &Classes) -> Option<Vec<Leaf>> {
    fn walk(
        ty: &Type,
        classes: &Classes,
        path: &mut Vec<usize>,
        out: &mut Vec<Leaf>,
    ) -> Option<()> {
        if path.len() > MAX_DEPTH || out.len() >= MAX_LEAVES {
            return None;
        }
        let mut child = |i, ty: &Type| {
            path.push(i);
            let result = walk(ty, classes, path, out);
            path.pop();
            result
        };
        match ty {
            Type::Integer(t) => out.push(Leaf {
                path: path.clone(),
                ty: *t,
            }),
            Type::Tuple(fields) if !fields.is_empty() => {
                for (i, t) in fields.iter().enumerate() {
                    child(i, t)?;
                }
            }
            Type::Class { .. } | Type::Record { .. } => {
                let fields = match ty {
                    Type::Record { fields, .. } => fields,
                    _ => &classes.get(&ty.class_key())?.fields,
                };
                if fields.is_empty() {
                    return None;
                }
                for (i, field) in fields.iter().enumerate() {
                    child(i, &field.ty)?;
                }
            }
            _ => return None,
        }
        Some(())
    }
    let mut out = vec![];
    walk(ty, classes, &mut vec![], &mut out)?;
    (out.len() >= 2).then_some(out)
}

pub(super) struct Column {
    pub calls: BTreeMap<usize, (usize, usize)>,
    pub loads: BTreeMap<usize, (usize, usize)>,
    pub snapshots: BTreeMap<usize, usize>,
    pub readers: BTreeMap<usize, Reader>,
    pub writes: BTreeMap<usize, WriteBack>,
    pub width: usize,
    pub mask: usize,
}

// A leaf helper can read the packed payload where it actually needs it.
// In particular, a branch choosing between fields need only fetch one.
// Keep the ordinary entry for other callers and for recursive paths.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Reader {
    pub target: usize,
    pub argument: usize,
    pub slot: usize,
    pub offsets: BTreeMap<usize, usize>,
}

impl Reader {
    fn plan(
        program: &Program,
        target: usize,
        argument: usize,
        slot: usize,
        fields: &[Leaf],
    ) -> Option<Self> {
        let f = &program.functions[target];
        let parameter = *f.parameters.get(argument)?;
        if f.blocks.len() > 64
            || f.locals.len() > 64
            || f.name.starts_with('$')
            || f.foreign_import.is_some()
            || f.c_export.is_some()
            || !matches!(f.result, Type::Integer(_))
        {
            return None;
        }
        for &p in &f.parameters {
            let other = &f.locals[p];
            if p != parameter && (other.view.is_some() || !matches!(other.ty, Type::Integer(_))) {
                return None;
            }
        }
        for b in &f.blocks {
            if let T::Evaluate { operation, .. } = &b.terminator {
                if !matches!(
                    operation,
                    Op::Borrow(_)
                        | Op::Copy(_)
                        | Op::Use(_)
                        | Op::Cast(..)
                        | Op::Unary(..)
                        | Op::Binary(..)
                ) {
                    return None;
                }
            }
        }
        let graph = Graph::new(f, &program.functions);
        let mut todo = vec![parameter];
        let mut seen = BTreeSet::new();
        let mut offsets = BTreeMap::new();
        while let Some(k) = todo.pop() {
            if !seen.insert(k)
                || f.locals[k].view != Some(Access::Readonly)
                || f.drop_reads.contains(&k)
            {
                return None;
            }
            for &pc in &graph.uses[k] {
                let (op, dst) = graph.op(pc)?;
                match op {
                    Op::Borrow(p)
                        if p.local == k
                            && p.projections == [Projection::Dereference]
                            && graph.single(dst)? == pc =>
                    {
                        todo.push(dst)
                    }
                    Op::Copy(p) if p.local == k && f.locals[dst].view.is_none() => {
                        let index = scalar(fields, &path(&[], p, true)?, &f.locals[dst].ty)?;
                        offsets.insert(pc, index);
                    }
                    _ => return None,
                }
            }
        }
        (!offsets.is_empty()).then_some(Self {
            target,
            argument,
            slot,
            offsets,
        })
    }
}

fn path(prefix: &[usize], p: &Place, view: bool) -> Option<Vec<usize>> {
    let projections = if view {
        p.projections.strip_prefix(&[Projection::Dereference])?
    } else {
        &p.projections
    };
    let mut result = prefix.to_vec();
    for projection in projections {
        let Projection::Field(i) = projection else {
            return None;
        };
        if result.len() >= MAX_DEPTH {
            return None;
        }
        result.push(*i);
    }
    Some(result)
}

fn scalar(fields: &[Leaf], path: &[usize], ty: &Type) -> Option<usize> {
    fields
        .iter()
        .position(|l| l.path == path && *ty == Type::Integer(l.ty))
}

// A snapshot must not be observed by a use from a previous iteration.
// Follow the unbranched success segment up to its first control transfer.
fn segment(f: &Function, at: usize) -> BTreeSet<usize> {
    let mut pc = at;
    let mut blocks = BTreeSet::new();
    for _ in 0..128 {
        pc = match f.blocks[pc].terminator {
            T::Evaluate { next, .. } | T::EndStorage { next, .. } | T::CheckPlace { next, .. } => {
                next
            }
            _ => break,
        };
        if !blocks.insert(pc) {
            break;
        }
    }
    blocks
}

// Keep the use-graph proof independent from the flow-sensitive COLI
// result. Either one can reject a proposed layout after ABI lowering.
#[derive(Default)]
pub(super) struct Contracts {
    summaries: std::cell::OnceCell<Option<Vec<mir::field_paths::Summary>>>,
    identities: std::cell::OnceCell<BTreeSet<String>>,
}
impl Contracts {
    // Called only after leaves() has bounded and validated the whole tree.
    // Packing would discard live fields or the identity of a nested owner,
    // even when all observed leaves happen to be integers.
    fn packable(&self, program: &Program, ty: &Type) -> bool {
        if program.destructors.entry(ty).is_some() {
            return false;
        }
        let fields = match ty {
            Type::Integer(_) => return true,
            Type::Tuple(fields) => return fields.iter().all(|t| self.packable(program, t)),
            Type::Record { fields, .. } => fields,
            Type::Class { .. } => {
                let key = ty.class_key();
                let tracked = self
                    .identities
                    .get_or_init(|| mir::objects::identity_classes(program).collect());
                if tracked.contains(&key) {
                    return false;
                }
                &program.classes[&key].fields
            }
            _ => return false,
        };
        fields.iter().all(|field| self.packable(program, &field.ty))
    }

    pub(super) fn summaries(
        &self,
        program: &Program,
        effects: &[bool],
    ) -> Option<&[mir::field_paths::Summary]> {
        self.summaries
            .get_or_init(|| mir::field_paths::infer(program, effects))
            .as_deref()
    }
}

struct Accesses<'a> {
    program: &'a Program,
    effects: &'a [bool],
    contracts: &'a Contracts,
    graphs: BTreeMap<usize, Graph<'a>>,
    remaining: usize,
    readers: BTreeMap<usize, Reader>,
}

impl<'a> Accesses<'a> {
    fn new(program: &'a Program, effects: &'a [bool], contracts: &'a Contracts) -> Self {
        Self {
            program,
            effects,
            contracts,
            graphs: BTreeMap::new(),
            remaining: MAX_EDGES,
            readers: BTreeMap::new(),
        }
    }

    // Only the integer leaves loaded by the reachable operations are needed.
    // Reborrowed result paths come from COLI's verified return contract.
    fn reads(&mut self, caller: usize, at: usize, slot: usize, fields: &[Leaf]) -> Option<usize> {
        let functions = &self.program.functions;
        let local = segment(&functions[caller], at);
        let mut todo = vec![(caller, slot, Vec::new())];
        let mut seen = BTreeSet::new();
        let mut mask = 0;
        while let Some((id, k, prefix)) = todo.pop() {
            if !seen.insert((id, k, prefix.clone())) {
                continue;
            }
            let f = &functions[id];
            if (id == caller && f.parameters.contains(&k))
                || f.foreign_import.is_some()
                || f.c_export.is_some()
                || self.effects[id]
                || f.drop_reads.contains(&k)
                || f.blocks.len() > 2048
                || f.locals.len() > 4096
            {
                return None;
            }
            let g = self
                .graphs
                .entry(id)
                .or_insert_with(|| Graph::new(f, functions));
            let view = f.locals[k].view;
            if view == Some(Access::Mutable)
                || (if f.parameters.contains(&k) {
                    !g.defs[k].is_empty()
                } else {
                    g.single(k).is_none()
                })
            {
                return None;
            }
            for &b in &g.uses[k] {
                self.remaining = self.remaining.checked_sub(1)?;
                if id == caller && !local.contains(&b) {
                    return None;
                }
                let returns_view = match &f.blocks[b].terminator {
                    T::Return(Operand::Local(v)) => *v == k,
                    T::Return(Operand::Address(p)) => {
                        p.local == k && path(&prefix, p, true).is_some()
                    }
                    _ => false,
                };
                if returns_view
                    && id != caller
                    && f.result_view.is_some()
                    && view == Some(Access::Readonly)
                {
                    // Caller uses of this alias were queued at CallView.
                    continue;
                }
                let (op, dst) = g.op(b)?;
                let dest = &f.locals[dst];
                match op {
                    Op::Copy(p) if p.local == k && dest.view.is_none() => {
                        let part = path(&prefix, p, view.is_some())?;
                        if let Some(i) = scalar(fields, &part, &dest.ty) {
                            mask |= 1usize << i;
                        } else if matches!(dest.ty, Type::Tuple(_) | Type::Record { .. }) {
                            todo.push((id, dst, part));
                        } else {
                            return None;
                        }
                    }
                    Op::Borrow(p) if p.local == k && dest.view == Some(Access::Readonly) => {
                        todo.push((id, dst, path(&prefix, p, view.is_some())?));
                    }
                    Op::Use(Operand::Local(src)) if *src == k && dest.view == view => {
                        todo.push((id, dst, prefix.clone()));
                    }
                    Op::Call(to, args)
                    | Op::CallView {
                        function: to,
                        arguments: args,
                        ..
                    } => {
                        let target = &functions[*to];
                        let mut found = false;
                        for (pos, arg) in args.iter().enumerate() {
                            let arg_path = match arg {
                                Operand::Address(p) if p.local == k => {
                                    path(&prefix, p, view.is_some())?
                                }
                                Operand::Local(i) if *i == k && view.is_none() => prefix.clone(),
                                Operand::Local(i) if *i == k => return None,
                                _ => continue,
                            };
                            let formal = *target.parameters.get(pos)?;
                            if !matches!(
                                (arg, target.locals[formal].view),
                                (Operand::Address(_), Some(Access::Readonly))
                                    | (Operand::Local(_), None)
                            ) {
                                return None;
                            }
                            if matches!(arg, Operand::Address(_)) {
                                use mir::field_paths::Effect;
                                let contracts =
                                    self.contracts.summaries(self.program, self.effects)?;
                                if let Some(paths) = contracts[*to].get(&pos) {
                                    for (effect, suffix) in paths {
                                        match effect {
                                            Effect::Read => {
                                                let mut access = arg_path.clone();
                                                access.extend_from_slice(suffix);
                                                let i = fields
                                                    .iter()
                                                    .position(|leaf| leaf.path == access)?;
                                                mask |= 1usize << i;
                                            }
                                            Effect::Return if matches!(op, Op::CallView { .. }) => {
                                            }
                                            _ => return None,
                                        }
                                    }
                                }
                                if id == caller
                                    && arg_path.is_empty()
                                    && matches!(op, Op::Call(..))
                                    && self.readers.len() < 4
                                {
                                    if let Some(reader) =
                                        Reader::plan(self.program, *to, pos, slot, fields)
                                    {
                                        self.readers.insert(b, reader);
                                    }
                                }
                            }
                            if let Op::CallView { contract, .. } = op {
                                if contract.access != Access::Readonly
                                    || contract.origins.len() != 1
                                    || target.result_view.as_ref() != Some(contract)
                                {
                                    return None;
                                }
                                let origin = contract.origins.first()?;
                                if origin.parameter != pos {
                                    return None;
                                }
                                let p = Place {
                                    local: formal,
                                    projections: origin.path.clone(),
                                };
                                let returned = path(
                                    &arg_path,
                                    &p,
                                    p.projections.first() == Some(&Projection::Dereference),
                                )?;
                                todo.push((id, dst, returned));
                            } else if target.result_view.is_some() || target.result.contains_views()
                            {
                                return None;
                            }
                            found = true;
                            todo.push((*to, formal, arg_path));
                        }
                        if !found {
                            return None;
                        }
                    }
                    _ => return None,
                }
            }
        }
        Some(mask)
    }
}

impl Graph<'_> {
    pub(super) fn column(
        &self,
        id: usize,
        root: usize,
        sites: &[Site],
        program: &Program,
        effects: &[bool],
        contracts: &Contracts,
    ) -> Option<Column> {
        let fields = leaves(self.f.vector_element(root)?, &program.classes)?;
        if !sites
            .iter()
            .any(|s| self.functions[s.target].name.starts_with("$core_vec.push$"))
        {
            return None;
        }
        let raw = self.observe(id, root, sites, program, effects, contracts)?;
        let mask = raw.mask;
        raw.pack(&fields, mask)
    }

    // Leave offsets as leaf ordinals until the demands of every reachable
    // producer and consumer have been joined.
    pub(super) fn observe(
        &self,
        id: usize,
        root: usize,
        sites: &[Site],
        program: &Program,
        effects: &[bool],
        contracts: &Contracts,
    ) -> Option<Column> {
        let element = self.f.vector_element(root)?;
        let fields = leaves(element, &program.classes)?;
        if !contracts.packable(program, element) {
            return None;
        }
        let mut mask = 0usize;
        let mut loads = BTreeMap::new();
        let mut snapshots = BTreeMap::new();
        let mut writes = BTreeMap::new();
        let mut calls = vec![];
        let mut access = Accesses::new(program, effects, contracts);
        for site in sites {
            if site.argument != 0 {
                return None;
            }
            let callee = &self.functions[site.target];
            let name = &callee.name;
            if name.starts_with("$core_vec.len$") {
                continue;
            }
            let (op, slot) = self.op(site.call)?;
            if name.starts_with("$core_vec.at$") {
                if !matches!(op, Op::CallView { .. })
                    || callee.result_view.as_ref()?.access != Access::Readonly
                    || self.single(slot)? != site.call
                    || self.f.locals[slot].ty != *element
                {
                    return None;
                }
                let direct = self.uses[slot]
                    .iter()
                    .map(|&pc| {
                        let (Op::Copy(p), dst) = self.op(pc)? else {
                            return None;
                        };
                        if p.local != slot || self.f.locals[dst].view.is_some() {
                            return None;
                        }
                        let i = scalar(&fields, &path(&[], p, true)?, &self.f.locals[dst].ty)?;
                        Some((pc, i))
                    })
                    .collect::<Option<Vec<_>>>();
                if let Some(direct) = direct {
                    for (pc, i) in direct {
                        mask |= 1usize << i;
                        loads.insert(pc, (slot, i));
                    }
                } else {
                    let read = access.reads(id, site.call, slot, &fields)?;
                    mask |= read;
                    snapshots.insert(slot, read);
                }
            } else if name.starts_with("$core_vec.__index_write$") {
                if !matches!(op, Op::CallView { .. })
                    || callee.result_view.as_ref()?.access != Access::Mutable
                    || self.single(slot)? != site.call
                    || self.f.locals[slot].ty != *element
                {
                    return None;
                }
                let (last, touched, write) = access.mutation(self, site.call, slot, &fields)?;
                if writes.insert(last, write).is_some() {
                    return None;
                }
                snapshots.insert(slot, touched);
                mask |= touched;
            } else if name.starts_with("$core_vec.push$") || name.starts_with("$core_vec.set$") {
                if !matches!(op, Op::Call(..)) {
                    return None;
                }
            } else {
                return None;
            }
            calls.push((site.call, site.target));
        }
        Some(Column {
            calls: calls.into_iter().map(|(pc, t)| (pc, (t, mask))).collect(),
            loads,
            snapshots,
            readers: access.readers,
            writes,
            width: 0,
            mask,
        })
    }
}

impl Column {
    pub(super) fn pack(mut self, fields: &[Leaf], mask: usize) -> Option<Self> {
        if mask == 0 || self.mask & !mask != 0 || mask.count_ones() as usize >= fields.len() {
            return None;
        }
        let mut offsets = BTreeMap::new();
        let mut width = 0;
        for (i, field) in fields.iter().enumerate() {
            if mask >> i & 1 == 1 {
                offsets.insert(i, width);
                width += field.bytes();
            }
        }
        for i in self.loads.values_mut().map(|(_, i)| i).chain(
            self.readers
                .values_mut()
                .flat_map(|reader| reader.offsets.values_mut()),
        ) {
            *i = *offsets.get(i)?;
        }
        for update in self.writes.values_mut() {
            update.mask = mask;
        }
        self.width = width;
        self.mask = mask;
        for (_, value) in self.calls.values_mut() {
            *value = mask;
        }
        Some(self)
    }
}

// Validate the ABI from logical paths, independently of the optimizer's
// ordinal-to-offset calculation. Never assume that the source has no padding.
pub(super) fn certify(
    program: &Program,
    f: &Function,
    element: &Type,
    column: &Column,
) -> Option<()> {
    let fields = leaves(element, &program.classes)?;
    let mut next = 0;
    let mut offsets = BTreeMap::new();
    for (i, leaf) in fields.iter().enumerate() {
        let mut ty = element;
        for &index in &leaf.path {
            if program.destructors.entry(ty).is_some() {
                return None;
            }
            ty = match ty {
                Type::Tuple(fields) => fields.get(index)?,
                Type::Record { fields, .. } => &fields.get(index)?.ty,
                Type::Class { .. } => &program.classes.get(&ty.class_key())?.fields.get(index)?.ty,
                _ => return None,
            };
        }
        if *ty != Type::Integer(leaf.ty) {
            return None;
        }
        if column.mask >> i & 1 != 0 {
            let path: Vec<_> = std::iter::once(Projection::Dereference)
                .chain(leaf.path.iter().copied().map(Projection::Field))
                .collect();
            if offsets.insert(path, (next, ty)).is_some() {
                return None;
            }
            next += leaf.bytes();
        }
    }
    if offsets.len() != column.mask.count_ones() as usize || next != column.width {
        return None;
    }
    let mut slots = BTreeSet::new();
    for (&pc, &(target, mask)) in &column.calls {
        let T::Evaluate {
            operation,
            destination,
            ..
        } = &f.blocks.get(pc)?.terminator
        else {
            return None;
        };
        let method = program.functions.get(target)?;
        if mask != column.mask
            || mir::suspension::callee(operation) != Some(target)
            || method.vector_element(*method.parameters.first()?)? != element
        {
            return None;
        }
        if matches!(operation, Op::CallView { .. }) {
            slots.insert(destination.local);
        }
    }
    for (&slot, &read) in &column.snapshots {
        if !slots.contains(&slot) || read & !column.mask != 0 {
            return None;
        }
    }
    for (&pc, update) in &column.writes {
        if update.mask != column.mask
            || update.written == 0
            || update.written & !column.snapshots.get(&update.slot)? != 0
            || f.locals[update.slot].view != Some(Access::Mutable)
            || !matches!(f.blocks.get(pc)?.terminator, T::Evaluate { .. })
        {
            return None;
        }
    }
    for (&call, reader) in &column.readers {
        let T::Evaluate {
            operation: Op::Call(target, args),
            ..
        } = &f.blocks.get(call)?.terminator
        else {
            return None;
        };
        if *target != reader.target
            || !column.snapshots.contains_key(&reader.slot)
            || !matches!(args.get(reader.argument)?, Operand::Address(_))
        {
            return None;
        }
        let target = program.functions.get(*target)?;
        let parameter = *target.parameters.get(reader.argument)?;
        if target.locals[parameter].ty != *element
            || target.locals[parameter].view != Some(Access::Readonly)
        {
            return None;
        }
        for (&pc, &offset) in &reader.offsets {
            let T::Evaluate {
                operation: Op::Copy(p),
                destination,
                ..
            } = &target.blocks.get(pc)?.terminator
            else {
                return None;
            };
            if offsets.get(&p.projections) != Some(&(offset, &target.locals[destination.local].ty))
            {
                return None;
            }
        }
    }
    for (&pc, &(slot, offset)) in &column.loads {
        let T::Evaluate {
            operation: Op::Copy(p),
            destination,
            ..
        } = &f.blocks.get(pc)?.terminator
        else {
            return None;
        };
        if !slots.contains(&slot)
            || p.local != slot
            || column.snapshots.contains_key(&slot)
            || offsets.get(&p.projections) != Some(&(offset, &f.locals[destination.local].ty))
        {
            return None;
        }
    }
    Some(())
}
