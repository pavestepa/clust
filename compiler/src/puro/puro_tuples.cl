// Connect every ABI-equivalent slot before choosing a narrower layout.
// Uses outside this closed graph pin the complete connected component.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.hir.{Node,copy_place};
use crate.nominals.Registry;
use crate.puro_demand.{Demand,eligible};
use crate.ir_text.{hex,id};
use crate.expressions.copy_name;

fn bit(i: usize): u64 {
    let one: u64 = 1;
    return one << (i as u64);
}

fn pop(mask: u64): usize {
    var value = mask;
    var n: usize = 0;
    while value!=0 { value = value & (value-1); n += 1; }
    return n;
}

class Groups {
    pub widths: Array<usize>;
    pub parent: Array<usize>;
    pub fixed: Array<bool>;
    pub mask: Array<u64>;

    new() {
        let widths: Array<usize> = [];
        let parent: Array<usize> = [];
        let fixed: Array<bool> = [];
        let mask: Array<u64> = [];
        self.widths = widths;
        self.parent = parent;
        self.fixed = fixed;
        self.mask = mask;
    }

    pub fn add(var self, key: String, fixed: bool, mask: u64, types: Registry) {
        let n = if eligible(key,types) {types.products[types.shape(key)].fields.len()} else {0};
        self.parent.push(self.widths.len());
        self.widths.push(n);
        self.fixed.push(fixed || n==0);
        self.mask.push(mask);
    }

    pub fn root(self, i: usize): usize {
        var k = i;
        while self.parent[k]!=k { k = self.parent[k]; }
        return k;
    }

    fn connect(var self, left: usize, right: usize) {
        let a = self.root(left);
        let b = self.root(right);
        if a<b { self.parent[b] = a; }
        else { self.parent[a] = b; }
    }

    fn call(var self, base: usize, d: Demand, b: Block, callee: Builder) {
        let target = d.base[b.slot];
        let plain = b.target.children.len()==0;
        var i: usize = 0;
        while i<callee.parameters.len() {
            let p = target+callee.parameters[i];
            if self.widths[p]!=0 {
                if plain && i<b.args.len() && b.args[i].kind==1 { self.connect(base+b.args[i].slot,p); }
                else { self.fixed[p] = true; }
            }
            if i<b.args.len() && b.args[i].kind==2 { self.fixed[base+b.args[i].slot] = true; }
            i += 1;
        }
        let result = target+callee.locals.len();
        if self.widths[result]!=0 {
            if plain { self.connect(base+b.target.slot,result); }
            else { self.fixed[result] = true; }
        }
    }

    pub fn visit(var self, base: usize, result: usize, d: Demand, graphs: Array<Builder>, views: Array<bool>, b: Block) {
        if b.kind==2 && self.widths[result]!=0 {
            if b.target.kind==1 { self.connect(result,base+b.target.slot); }
            else { self.fixed[result] = true; }
            return;
        }
        if b.kind==7 {
            let slot = base+b.target.slot;
            if b.op==8 && !views[b.slot] {
                self.call(base,d,b,graphs[b.slot]);
                if b.target.children.len()==0 { return; }
            }
            if b.target.children.len()==0 {
                if b.op==9 && self.widths[slot]!=0 { return; }
                if b.op==2 || (b.op==1 && b.args[0].kind==1) {
                    let p = b.args[0];
                    let src = base+p.slot;
                    if self.widths[src]!=0 {
                        if p.children.len()==0 { self.connect(src,slot); }
                        else {
                            self.fixed[slot] = true;
                            if p.children.len()==1 && p.children[0].kind==2 && p.children[0].slot<64 {
                                let mask = self.mask[src] | bit(p.children[0].slot);
                                self.mask[src] = mask;
                            } else { self.fixed[src] = true; }
                        }
                        return;
                    }
                }
            }
            self.fixed[slot] = true;
        }
        if b.target.kind==1 || b.target.kind==2 { self.fixed[base+b.target.slot] = true; }
        var i: usize = 0;
        while i<b.args.len() {
            let a = b.args[i];
            if a.kind==1 || a.kind==2 { self.fixed[base+a.slot] = true; }
            i += 1;
        }
    }
}

fn narrow(key: String, mask: u64, var types: Registry, span: crate.source.Span): String {
    let product = types.shape(key);
    let n = pop(mask);
    if n==1 { return copy_name(types.products[product].fields[0].name); }
    var fields: Array<crate.value_types.ValueType> = [];
    while fields.len()<n { fields.push(types.products[product].fields[0].duplicate()); }
    var errors: Array<crate.diagnostic.Diagnostic> = [];
    let ty = types.tuple(fields,span,errors);
    if errors.len()!=0 { return String.new(""); }
    return copy_name(ty.name);
}

pub class Layouts {
    pub active: bool;
    base: Array<usize>;
    masks: Array<u64>;
    new() {
        self.active = false;
        let base: Array<usize> = [];
        let masks: Array<u64> = [];
        self.base = base;
        self.masks = masks;
    }

    pub fn select(var self, functions: Array<Node>, graphs: Array<Builder>, d: Demand, effects: Array<bool>,
                  indirect: Array<bool>, foreign: Array<bool>, views: Array<bool>, types: Registry,
                  explain: bool, var out: String) {
        var found = false;
        var i: usize = 0;
        while i<types.products.len() {
            if eligible(types.products[i].ty.name,types) { found = true; break; }
            i += 1;
        }
        if !found { return; }
        var groups = Groups.new();
        i = 0;
        while i<graphs.len() {
            let f = graphs[i];
            let base = d.base[i];
            self.base.push(base);
            var j: usize = 0;
            while j<f.locals.len() {
                let pin = effects[i] || foreign[i] || (f.locals[j].flags & 3)!=0 ||
                          (indirect[i] && crate.provenance.contains(f.parameters,j)) || d.kind[base+j]>1;
                groups.add(f.locals[j].ty,pin,d.mask[base+j],types);
                j += 1;
            }
            groups.add(f.result,!d.closed[i],0,types);
            i += 1;
        }
        i = 0;
        while i<graphs.len() {
            let base = d.base[i];
            let f = graphs[i];
            var pc: usize = 0;
            while pc<f.blocks.len() {
                groups.visit(base,base+f.locals.len(),d,graphs,views,f.blocks[pc]);
                pc += 1;
            }
            i += 1;
        }
        i = 0;
        while i<groups.parent.len() {
            let root = groups.root(i);
            let mask = groups.mask[root] | groups.mask[i];
            if groups.fixed[i] { groups.fixed[root] = true; }
            groups.mask[root] = mask;
            i += 1;
        }
        i = 0;
        while i<graphs.len() {
            var j: usize = 0;
            while j<=graphs[i].locals.len() {
                let root = groups.root(d.base[i]+j);
                let mask = groups.mask[root];
                if !groups.fixed[root] && mask!=0 && pop(mask)<groups.widths[root] {
                    self.active = true;
                    self.masks.push(mask);
                    if explain {
                        out.append("PURO ");
                        out.append_string(functions[i].name);
                        if j==graphs[i].locals.len() { out.append(" result"); }
                        else { out.append_string(id(" local ",j)); }
                        out.append(": compact tuple fields 0x");
                        var digits: usize = 1;
                        while digits<16 && (mask >> ((4*digits) as u64))!=0 { digits += 1; }
                        hex(out,mask,digits,false);
                        out.append("\n");
                    }
                } else { self.masks.push(0); }
                j += 1;
            }
            i += 1;
        }
    }

    pub fn apply(self, var f: Builder, index: usize, span: crate.source.Span, var types: Registry): bool {
        if !self.active { return true; }
        let base = self.base[index];
        var i: usize = 0;
        while i<=f.locals.len() {
            let mask = self.masks[base+i];
            if mask!=0 {
                let key = if i==f.locals.len() {copy_name(f.result)} else {copy_name(f.locals[i].ty)};
                let ty = narrow(key,mask,types,span);
                if ty.len()==0 { return false; }
                if i==f.locals.len() { f.result = ty; }
                else { f.locals[i].ty = ty; }
            }
            i += 1;
        }
        i = 0;
        while i<f.blocks.len() {
            let pc = i+0;
            i += 1;
            if f.blocks[pc].kind!=7 { continue; }
            let op = f.blocks[pc].op+0;
            if op==9 {
                let mask = self.masks[base+f.blocks[pc].target.slot];
                if mask==0 { continue; }
                var args: Array<Node> = [];
                var j: usize = 0;
                while j<f.blocks[pc].args.len() {
                    if j<64 && (mask & bit(j))!=0 { args.push(copy_place(f.blocks[pc].args[j])); }
                    j += 1;
                }
                if args.len()!=pop(mask) { return false; }
                if args.len()==1 { f.blocks[pc].op = 1; }
                f.blocks[pc].args = args;
            } else if op==2 && f.blocks[pc].args[0].children.len()==1 {
                let mask = self.masks[base+f.blocks[pc].args[0].slot];
                if mask==0 { continue; }
                let k = f.blocks[pc].args[0].children[0].slot+0;
                if k>=64 || (mask & bit(k))==0 { return false; }
                var p = copy_place(f.blocks[pc].args[0]);
                if pop(mask)==1 { p.children.pop(); }
                else { p.children[0].slot = pop(mask & (bit(k)-1)); }
                var replacement: Array<Node> = [];
                replacement.push(p);
                f.blocks[pc].args = replacement;
            }
        }
        return true;
    }
}
