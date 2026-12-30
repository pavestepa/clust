// M6. A local may lend its storage to synchronous callees only when every
// reborrow ends inside the call tree. Inspect the final MIR, including all
// arms of lowered interface calls. Unknown edges are escapes.
use core.string.String;
use crate.flow.{Block,Builder};
use crate.hir.Node;
use crate.ir_body.{Body,Value};
use crate.ir_aliases.Plan;
use crate.ir_module.Module;
use crate.ir_text.{id,number,starts};
use crate.ir_format.{fmt1,fmt2,fmt3,fmt4};
use crate.nominals.Registry;
use crate.puro_graph.{Graph,Site,direct,method};
use crate.provenance.contains;

pub class Lease {
    pub owner: usize;
    pub def: usize;
    pub buffer: usize;
    // Zero for a byte vector itself, otherwise one plus its field index.
    pub path: usize;
    pub fields: usize;
    pub narrow: bool;
    new(owner: usize, def: usize, buffer: usize, path: usize, fields: usize, narrow: bool) {
        self.owner = owner;
        self.def = def;
        self.buffer = buffer;
        self.path = path;
        self.fields = fields;
        self.narrow = narrow;
    }
}

fn bytes(key: String): bool { return key.equals(String.new("$core_vec<u8>")); }

// Each parameter summary describes one candidate field. State 0 is an
// escape or a cycle under review. Bit 0 permits reads, bit 1 writes.
// Bits 2..4 identify text, fill and range sinks that can see the stack tag.
class Summary {
    pub callee: usize;
    pub argument: usize;
    pub path: usize;
    pub state: u8;
    new(callee: usize, argument: usize, path: usize) {
        self.callee = callee;
        self.argument = argument;
        self.path = path;
        self.state = 0;
    }
}

fn compatible(m: Module, index: usize): bool {
    if m.views[index] { return false; }
    for p in m.pools { if p.owner==index { return false; } }
    for r in m.regions { if r.id==index { return false; } }
    for c in m.columns { if c.owner==index { return false; } }
    for s in m.identities { if s.function==index { return false; } }
    return true;
}

fn members(m: Module, key: String, types: Registry, var paths: Array<usize>): bool {
    let owner = types.find(key);
    if owner==types.instances.len() || !types.instances[owner].handle ||
       m.tracked(key,0)!=0 || m.drop_for(key)!=0 { return false; }
    let rec = types.instances[owner];
    var i: usize = 0;
    while i<rec.fields.len() {
        let field = rec.fields[i].name;
        if bytes(field) {
            if paths.len()>=4 || (paths.len()!=0 && crate.puro_models.stage()<12) { return false; }
            paths.push(i+1);
        } else if crate.ir_types.width(field)==0 { return false; }
        i += 1;
    }
    return paths.len()!=0;
}

// The one plain definition is allowed to have stores through its referent.
// Rebinding the reference itself would require a join of origins.
fn unique(f: Builder, at: usize, slot: usize): bool {
    if contains(f.parameters,slot) { return false; }
    var i: usize = 0;
    while i<f.blocks.len() {
        let k = f.blocks[i];
        if i!=at && k.kind==7 && k.target.slot==slot && k.target.children.len()==0 { return false; }
        i += 1;
    }
    return true;
}

fn copied_into(f: Builder, graph: Graph, functions: Array<Node>, pc: usize): bool {
    let k = f.blocks[pc];
    if k.op!=1 || k.args.len()!=1 || k.args[0].kind!=1 { return false; }
    let source = k.args[0].slot;
    let def = graph.defs[source];
    if def>=graph.n || graph.single(source)!=pc { return false; }
    let call = f.blocks[def];
    return call.op==8 && bytes(f.locals[source].ty) && starts(functions[call.slot].name,"$core_vec.copy$");
}

// Inspect only the tracked operand. A call may work with unrelated raw
// pointers, but passing this loan to native code would make it observable.
pub fn sink(plan: u8): u8 {
    if plan==6 { return 16; }
    if crate.puro_models.stage()>=12 {
        if plan==4 { return 4; }
        if plan==5 { return 8; }
    }
    return 0;
}

fn intrinsic(m: Module, functions: Array<Node>, f: Builder, graph: Graph, pc: usize, arg: usize): u8 {
    let k = f.blocks[pc];
    let name = functions[k.slot].name;
    if arg==0 {
        let op = method(name);
        if crate.puro_models.stage()>=12 {
            if op==4 { return 2; }
            if k.slot<m.bytes.len() {
                let plan = m.bytes[k.slot];
                if plan==1 || plan==2 { return 1; }
                let bulk = sink(plan);
                if bulk!=0 { return 2 | bulk; }
            }
        }
        if op==3 || starts(name,"$core_vec.copy$") { return 1; }
        if op==5 && (!m.views[k.slot] || graph.copied(f,pc,false)) { return 1; }
        if op==1 || op==2 || starts(name,"$core_vec.clear$") { return 2; }
    }
    if k.slot<m.bytes.len() && ((arg==1 && m.bytes[k.slot]==6) || (arg==2 && m.bytes[k.slot]==7)) { return 1; }
    return 0;
}

fn summary(var cache: Array<Summary>, m: Module, functions: Array<Node>, graphs: Array<Builder>,
           effects: Array<bool>, foreign: Array<bool>, callee: usize, argument: usize, path: usize, depth: usize): u8 {
    if depth>12 || callee>=graphs.len() || foreign[callee] || effects[callee] || !compatible(m,callee) { return 0; }
    let f = graphs[callee];
    if f.blocks.len()==0 || f.blocks.len()>512 || argument>=f.parameters.len() { return 0; }
    let param = f.parameters[argument];
    if (f.locals[param].flags & 3)==0 || f.locals[param].layout!=0 ||
       (path==0)!=bytes(f.locals[param].ty) { return 0; }
    var key: usize = 0;
    while key<cache.len() {
        let row = cache[key];
        if row.callee==callee && row.argument==argument && row.path==path { return row.state; }
        key += 1;
    }
    if key>=128 { return 0; }
    cache.push(Summary.new(callee,argument,path));
    let graph = Graph.new(f);
    var aliases: Array<usize> = [param];
    var paths: Array<usize> = [path];
    var result: u8 = 1;
    var pos: usize = 0;
    while pos<aliases.len() {
        let slot = aliases[pos]+0;
        let field = paths[pos]+0;
        pos += 1;
        var edge = graph.uses.starts[slot]+0;
        while edge<graph.uses.starts[slot+1] {
            let pc = graph.uses.targets[edge];
            edge += 1;
            let k = f.blocks[pc];
            if k.kind==6 && direct(k.target,slot) { continue; }
            if k.kind!=7 { return 0; }
            if k.target.children.len()!=0 {
                if field!=0 || !direct(k.target,slot) || !copied_into(f,graph,functions,pc) { return 0; }
                result = result | 2;
                continue;
            }
            if k.args.len()==0 { return 0; }
            if k.op==4 || k.op==12 || k.op==2 {
                let x = k.args[0];
                if k.args.len()!=1 || x.kind!=2 || x.slot!=slot || x.children.len()==0 ||
                   x.children[0].kind!=1 || x.children.len()>2 { return 0; }
                var next = field+0;
                if x.children.len()==2 {
                    if field==0 || x.children[1].kind!=2 { return 0; }
                    // Every vector sibling has its own independent proof.
                    if x.children[1].slot+1!=field { continue; }
                    next = 0;
                }
                let alias = k.target.slot;
                if k.op==2 || (f.locals[alias].flags & 3)==0 || !unique(f,pc,alias) ||
                   contains(aliases,alias) || aliases.len()>=128 { return 0; }
                aliases.push(alias);
                paths.push(next);
                continue;
            }
            if k.op!=8 { return 0; }
            var arg = k.args.len();
            var j: usize = 0;
            while j<k.args.len() {
                let x = k.args[j];
                if (x.kind==1 || x.kind==2) && x.slot==slot {
                    if arg!=k.args.len() || !direct(x,slot) { return 0; }
                    arg = j+0;
                }
                j += 1;
            }
            if arg==k.args.len() { return 0; }
            let name = functions[k.slot].name;
            let effect: u8 = if field==0 && (starts(name,"$core_vec.") || starts(name,"$core_bytes_")) {
                intrinsic(m,functions,f,graph,pc,arg)
            } else {
                summary(cache,m,functions,graphs,effects,foreign,k.slot,arg,field,depth+1)
            };
            if effect==0 { return 0; }
            result = result | effect;
        }
    }
    cache[key].state = result;
    return result;
}

fn closes(var cache: Array<Summary>, m: Module, functions: Array<Node>, graphs: Array<Builder>,
          effects: Array<bool>, foreign: Array<bool>, sites: Array<Site>, path: usize): u8 {
    var access: u8 = 0;
    var range = false;
    var reserve = false;
    var consumer = false;
    for site in sites {
        // M7 permits a private range assembled by trusted vector operations
        // and consumed synchronously. Keep all other core shapes on their
        // existing paths. At least one non-core consumer must be proven.
        if site.kind!=0 || starts(functions[site.target].name,"$core_") {
            if path!=0 || site.arg!=0 || crate.puro_models.stage()<7 { return 0; }
            if site.kind==2 { reserve = true; continue; }
            if site.target>=m.bytes.len() { return 0; }
            let bulk = sink(m.bytes[site.target]);
            if bulk==0 { return 0; }
            access = access | bulk;
            range = true;
            continue;
        }
        let state = summary(cache,m,functions,graphs,effects,foreign,site.target,site.arg,path,0);
        if state==0 { return 0; }
        access = access | state;
        consumer = true;
    }
    if range && consumer { return access | 32; }
    if reserve || (access & 2)==0 { return 0; }
    return access;
}

pub fn select(var m: Module, functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>,
              foreign: Array<bool>, plans: Array<Plan>, types: Registry) {
    var index: usize = 0;
    while index<graphs.len() {
        let owner = index+0;
        index += 1;
        let f = graphs[owner];
        if crate.puro_models.stage()>=12 && !crate.puro_models.allowed(m,owner,8) { continue; }
        if effects[owner] || foreign[owner] || f.blocks.len()>1024 || plans[owner].roots.len()!=0 ||
           !compatible(m,owner) { continue; }
        var allocs: Array<usize> = [];
        var i: usize = 0;
        while i<f.blocks.len() {
            if f.blocks[i].kind==7 && f.blocks[i].op==14 { allocs.push(i); }
            i += 1;
        }
        if allocs.len()==0 { continue; }
        let graph = Graph.new(f);
        var cache: Array<Summary> = [];
        var count: usize = 0;
        for at in allocs {
            if count>=4 { break; }
            let local = f.locals[f.blocks[at].target.slot];
            if local.layout!=0 { continue; }
            let vector = bytes(local.ty);
            var paths: Array<usize> = [];
            if vector { paths.push(0); }
            else if !members(m,local.ty,types,paths) { continue; }
            if !crate.arco.model_room(count,paths.len()) { continue; }
            let def = graph.constructed(f,functions,at,!vector);
            if def>=graph.n { continue; }
            let root = f.blocks[def].target.slot;
            var sites: Array<Site> = [];
            if f.locals[root].layout!=0 || !graph.sites(f,functions,root,sites) || sites.len()==0 { continue; }
            // Reject the whole group on any unknown path. In particular a
            // capacity read of the second field must not qualify the first.
            var access: u8 = 0;
            for path in paths {
                let proof = closes(cache,m,functions,graphs,effects,foreign,sites,path);
                if proof==0 { access = 0; break; }
                access = access | proof;
            }
            if access==0 { continue; }
            m.storage.bulk = m.storage.bulk | (access & 28);
            let rec = types.find(local.ty);
            let fields: usize = if vector {0} else {types.instances[rec].fields.len()};
            let small = !vector && crate.puro_models.narrow(m,types,rec,0);
            var buffer = def+0;
            for path in paths {
                m.storage.leases.push(Lease.new(owner,def,buffer,path,fields,small));
                buffer += f.blocks.len();
                count += 1;
                if !m.explain { continue; }
                if (access & 32)!=0 {
                    m.explanation.append_string(fmt3("PURO ~ M7 scoped range local ~ calls ~\n",functions[owner].name,number(root),number(sites.len())));
                } else {
                    m.explanation.append_string(fmt4("PURO ~ M6 scoped bytes local ~ path ~ calls ~\n",functions[owner].name,number(root),number(path),number(sites.len())));
                }
            }
        }
    }
}

pub fn slots(var b: Body, m: Module) {
    for lease in m.storage.leases {
        if lease.owner==b.index {
            b.out.append_string(fmt1("  %scope.data~ = alloca i8, i64 256, align 16\n",number(lease.buffer)));
        }
    }
}

// Bit 63 identifies a caller-owned buffer. The public length stays exact.
// Capacity inspection is excluded by the proof. Only empty initialized
// descriptors can be attached. A larger constructor result remains owned.
pub fn attach(var b: Body, m: Module, def: usize, dest: Value) {
    for lease in m.storage.leases {
        if lease.owner!=b.index || lease.def!=def { continue; }
        let pc = lease.buffer;
        let done = id("scope.ready",pc);
        var ptr = crate.expressions.copy_name(dest.text);
        if lease.path!=0 {
            let mask = b.tmp(fmt3("getelementptr ~, ptr ~, i32 0, i32 ~",dest.ty,dest.text,number(lease.fields)));
            let ty = String.new(if lease.narrow {"i8"} else {"i64"});
            let bits = b.load(ty,mask);
            let one: usize = 1;
            let flag = b.tmp(fmt3("and ~ ~, ~",ty,bits,number(one << (lease.path-1))));
            let live = b.tmp(fmt2("icmp ne ~ ~, 0",ty,flag));
            b.branch(live,id("scope.live",pc),done);
            b.out.append_string(fmt1("scope.live~:\n",number(pc)));
            ptr = b.tmp(fmt3("getelementptr ~, ptr ~, i32 0, i32 ~",dest.ty,dest.text,number(lease.path-1)));
        }
        let data = b.load(String.new("ptr"),ptr);
        let empty = b.tmp(fmt1("icmp eq ptr ~, null",data));
        b.branch(empty,id("scope.bind",pc),done);
        b.out.append_string(fmt1("scope.bind~:\n",number(pc)));
        let cap = b.tmp(fmt1("getelementptr { ptr, i64, i64 }, ptr ~, i32 0, i32 2",ptr));
        b.store(String.new("ptr"),id("%scope.data",pc),ptr);
        b.store(String.new("i64"),String.new("-9223372036854775552"),cap);
        b.out.append_string(fmt1("  br label %scope.ready~\n",number(pc)));
        b.out.append_string(fmt1("scope.ready~:\n",number(pc)));
    }
}
