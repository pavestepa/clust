//! Close each array representation over all reachable consumers, including
//! recursive calls. An unaccounted incoming edge pins the whole component.
use super::*;
use crate::mir::Projection;
use std::collections::BTreeSet;

type Key = (usize, usize);
type Edge = (usize, usize, usize);

struct Node {
    def: Option<usize>,
    methods: Vec<Site>,
    outgoing: Vec<(Key, Edge)>,
}

struct Network<'a> {
    program: &'a Program,
    effects: &'a [bool],
    nodes: BTreeMap<Key, Node>,
    incoming: BTreeMap<Key, BTreeSet<Edge>>,
    contracts: fields::Contracts,
}

impl Graph<'_> {
    // Follow every reborrow and linear ownership transfer. A view returned
    // to the caller, a stored descriptor or an opaque call is a boundary.
    fn connections(&self, id: usize, root: usize, def: Option<usize>) -> Option<Node> {
        let mut node = Node {
            def,
            methods: vec![],
            outgoing: vec![],
        };
        let mut work = vec![root];
        let mut seen = BTreeSet::new();
        while let Some(k) = work.pop() {
            if !seen.insert(k) || seen.len() > 512 || self.f.locals[k].ty != self.f.locals[root].ty
            {
                return None;
            }
            if self.f.parameters.contains(&k) && !self.defs[k].is_empty() {
                return None;
            }
            let whole = |p: &mir::Place| {
                p.local == k
                    && if self.f.locals[k].view.is_some() {
                        p.projections == [Projection::Dereference]
                    } else {
                        p.projections.is_empty()
                    }
            };
            for &pc in &self.uses[k] {
                let (op, dst) = self.op(pc)?;
                let (target, args) = match op {
                    Op::Move(p) | Op::Borrow(p) if whole(p) && self.single(dst)? == pc => {
                        work.push(dst);
                        continue;
                    }
                    Op::Use(Operand::Local(v)) if *v == k && self.single(dst)? == pc => {
                        work.push(dst);
                        continue;
                    }
                    Op::Call(to, args)
                    | Op::CallView {
                        function: to,
                        arguments: args,
                        ..
                    } => (*to, args),
                    _ => return None,
                };
                let f = &self.functions[target];
                let mut matched = false;
                for (pos, arg) in args.iter().enumerate() {
                    let direct = match arg {
                        Operand::Address(p) if p.local == k => whole(p),
                        Operand::Local(v) if *v == k => self.f.locals[k].view.is_none(),
                        _ => continue,
                    };
                    if !direct {
                        return None;
                    }
                    matched = true;
                    let formal = *f.parameters.get(pos)?;
                    if f.locals[formal].ty != self.f.locals[k].ty {
                        return None;
                    }
                    if f.name.starts_with("$core_vec.") {
                        if pos != 0 {
                            return None;
                        }
                        node.methods.push(Site {
                            call: pc,
                            target,
                            argument: pos,
                            borrow: pc,
                        });
                    } else if matches!(op, Op::Call(..))
                        && f.result_view.is_none()
                        && !f.result.contains_views()
                    {
                        node.outgoing.push(((target, formal), (id, pc, pos)));
                    } else {
                        return None;
                    }
                }
                if !matched {
                    return None;
                }
            }
        }
        Some(node)
    }
}

impl Network<'_> {
    fn collect(&mut self, plans: &Layouts) {
        let indirect = mir::copy_in_out::indirect_targets(self.program);
        for (id, f) in self.program.functions.iter().enumerate() {
            for (pc, block) in f.blocks.iter().enumerate() {
                if let T::Evaluate {
                    operation: Op::Call(to, _),
                    ..
                } = &block.terminator
                {
                    let callee = &self.program.functions[*to];
                    if !callee.name.starts_with('$') {
                        for (pos, &p) in callee.parameters.iter().enumerate() {
                            if callee.vector_element(p).is_some() {
                                self.incoming
                                    .entry((*to, p))
                                    .or_default()
                                    .insert((id, pc, pos));
                            }
                        }
                    }
                }
            }
            if f.name.starts_with('$')
                || self.effects[id]
                || f.foreign_import.is_some()
                || f.blocks.len() > 2048
                || f.locals.len() > 4096
            {
                continue;
            }
            let mut graph = None;
            if !indirect[id] && f.c_export.is_none() && self.program.main != Some(id) {
                for &k in &f.parameters {
                    if f.vector_element(k).is_none() {
                        continue;
                    }
                    let g = graph.get_or_insert_with(|| Graph::new(f, &self.program.functions));
                    if let Some(node) = g.connections(id, k, None) {
                        self.nodes.insert((id, k), node);
                    }
                }
            }
            for (alloc, b) in f.blocks.iter().enumerate() {
                let T::Evaluate {
                    operation: Op::AllocateClass(_),
                    destination,
                    ..
                } = &b.terminator
                else {
                    continue;
                };
                if f.vector_element(destination.local).is_none() {
                    continue;
                }
                let g = graph.get_or_insert_with(|| Graph::new(f, &self.program.functions));
                let Some((def, root)) = g.fresh(alloc) else {
                    continue;
                };
                if plans.get(&id).is_some_and(|s| {
                    s.stack.contains_key(&def) || s.views.values().any(|&v| v == root)
                }) {
                    continue;
                }
                if let Some(node) = g.connections(id, root, Some(def)) {
                    if !node.outgoing.is_empty() {
                        self.nodes.insert((id, root), node);
                    }
                }
            }
        }
    }

    fn component(&self, keys: &[Key], plans: &Layouts) -> Option<Component> {
        let mut incoming = BTreeMap::<Key, BTreeSet<Edge>>::new();
        let mut owners = 0;
        for key in keys {
            let node = self.nodes.get(key)?;
            owners += usize::from(node.def.is_some());
            for &(target, edge) in &node.outgoing {
                incoming.entry(target).or_default().insert(edge);
            }
        }
        if owners == 0 || keys.len() > 64 || incoming.is_empty() {
            return None;
        }
        for key in keys {
            if self.nodes[key].def.is_none()
                && (!incoming.contains_key(key) || incoming.get(key) != self.incoming.get(key))
            {
                return None;
            }
        }
        let (id, root) = keys[0];
        let functions = &self.program.functions;
        let element = functions[id].vector_element(root)?;
        let scalar = matches!(element, Type::Integer(_));
        let fields = if scalar {
            vec![]
        } else {
            leaves(element, &self.program.classes)?
        };
        let mut columns = vec![];
        let mut mask = 0usize;
        let mut roots = vec![];
        let mut mutates_len = false;
        let mut work = 0;
        for &(id, k) in keys {
            let node = &self.nodes[&(id, k)];
            let f = &functions[id];
            if f.vector_element(k)? != element {
                return None;
            }
            work += f.blocks.len();
            if work > 8192 {
                return None;
            }
            let graph = Graph::new(f, functions);
            let mut pushes = 0;
            for site in &node.methods {
                if plans.get(&id).is_some_and(|s| {
                    s.columns.contains_key(&site.call) || s.growth.contains_key(&site.call)
                }) {
                    return None;
                }
                let name = &functions[site.target].name;
                if name.starts_with("$core_vec.push$") {
                    pushes += 1;
                } else if !["at", "len", "set", "__index_write"]
                    .iter()
                    .any(|n| name.starts_with(&format!("$core_vec.{n}$")))
                {
                    return None;
                }
            }
            if let Some(def) = node.def {
                if pushes == 1 {
                    if let Some(r) = Reservation::prove(&graph, def, &node.methods) {
                        roots.push((id, k, r));
                    }
                }
            } else if pushes > 0 {
                mutates_len = true;
            }
            if scalar {
                if !graph.plain_accesses(&node.methods) {
                    return None;
                }
            } else {
                let c = graph.observe(
                    id,
                    k,
                    &node.methods,
                    self.program,
                    self.effects,
                    &self.contracts,
                )?;
                mask |= c.mask;
                columns.push((id, c));
            }
        }
        let compact = mask != 0 && (mask.count_ones() as usize) < fields.len();
        let width = if let Type::Integer(t) = element {
            t.bits() as usize / 8
        } else {
            fields
                .iter()
                .enumerate()
                .filter(|(i, _)| !compact || mask >> i & 1 != 0)
                .map(|(_, l)| l.bytes())
                .sum()
        };
        let mut packed = vec![];
        if compact {
            for (id, c) in columns {
                let c = c.pack(&fields, mask)?;
                fields::certify(self.program, &functions[id], element, &c)?;
                packed.push((id, c));
            }
        }
        roots.retain(|(_, _, r)| !mutates_len && r.fits(width));
        if roots.is_empty() && packed.is_empty() {
            return None;
        }
        let cost = keys.len() * 2
            + packed
                .iter()
                .map(|(_, c)| {
                    c.calls.len()
                        + c.loads.len()
                        + c.snapshots.len() * 4
                        + c.writes.len() * 4
                        + c.readers
                            .values()
                            .map(|r| functions[r.target].blocks.len())
                            .sum::<usize>()
                })
                .sum::<usize>();
        let saved = fields
            .iter()
            .map(|l| l.bytes())
            .sum::<usize>()
            .saturating_sub(width);
        let benefit = saved * keys.len()
            + roots
                .iter()
                .map(|(_, _, r)| r.avoided_growth())
                .sum::<usize>();
        Some(Component {
            packed,
            roots,
            cost,
            benefit,
            width,
            owners,
            nodes: keys.len(),
        })
    }
}

struct Component {
    packed: Vec<(usize, Column)>,
    roots: Vec<(usize, usize, Reservation)>,
    cost: usize,
    benefit: usize,
    width: usize,
    owners: usize,
    nodes: usize,
}

pub(super) fn extend(program: &Program, effects: &[bool], plans: &mut Layouts, explain: bool) {
    if !program.functions.iter().any(|f| {
        !f.name.starts_with('$') && f.parameters.iter().any(|&k| f.vector_element(k).is_some())
    }) {
        return;
    }
    let mut network = Network {
        program,
        effects,
        nodes: BTreeMap::new(),
        incoming: BTreeMap::new(),
        contracts: fields::Contracts::default(),
    };
    network.collect(plans);
    let mut edges = BTreeMap::<Key, Vec<Key>>::new();
    for (&key, node) in &network.nodes {
        for &(to, _) in &node.outgoing {
            edges.entry(key).or_default().push(to);
            edges.entry(to).or_default().push(key);
        }
    }
    let mut visited = BTreeSet::new();
    let mut candidates = vec![];
    let mut groups = vec![];
    for &start in edges.keys() {
        if visited.contains(&start) || groups.len() >= search::LIMIT {
            continue;
        }
        let mut work = vec![start];
        let mut keys = vec![];
        while let Some(key) = work.pop() {
            if visited.insert(key) {
                work.extend_from_slice(&edges[&key]);
                keys.push(key);
            }
        }
        if let Some(c) = network.component(&keys, plans) {
            candidates.push(search::Candidate {
                id: groups.len(),
                cost: c.cost,
                benefit: c.benefit,
            });
            groups.push(c);
        }
    }
    let chosen = search::choose(&candidates, REGION_BUDGET);
    for (i, c) in groups.into_iter().enumerate() {
        if !chosen.contains(&i) {
            continue;
        }
        if explain {
            eprintln!("PURO connected storage: {} owners, {} parameters, stride {} bytes, cost={} benefit={}",c.owners,c.nodes-c.owners,c.width,c.cost,c.benefit);
        }
        for (id, root, reserve) in c.roots {
            reserve.install(plans.entry(id).or_default());
            if explain {
                eprintln!(
                    "PURO {} local {root}: reserve exactly {} elements across calls",
                    program.functions[id].name, reserve.count
                );
            }
        }
        for (id, column) in c.packed {
            let layout = plans.entry(id).or_default();
            if explain && !column.calls.is_empty() {
                eprintln!(
                    "PURO {}: connected field mask {:#x}",
                    program.functions[id].name, column.mask
                );
            }
            if explain {
                for update in column.writes.values() {
                    eprintln!(
                        "PURO {}: write back field mask {:#x}",
                        program.functions[id].name, update.written
                    );
                }
            }
            layout.columns.extend(column.calls);
            layout.loads.extend(column.loads);
            layout.snapshots.extend(column.snapshots);
            layout.readers.extend(column.readers);
            layout.writes.extend(column.writes);
        }
    }
}
