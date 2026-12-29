// Persistent conditional LIRA proposals. The table stores neither block IDs
// nor proofs. A lookup can only nominate work for the current verifier.
use core.string.String;
use crate.hir.Node;
use crate.flow.Builder;
use crate.nominals.Registry;
use crate.calls.Edges;
use crate.ir_text.number;

extern "C" fn frontend_lira_target(): i32;
extern "C" fn frontend_lira_read(var bytes: Array<u8>): i32;
extern "C" fn frontend_lira_write(bytes: Array<u8>): i32;

// Use explicit low bits even when the compiler is itself built with checked
// arithmetic. Spans are irrelevant to these masks. The new graph owns them.
class Stamp {
    pub value: u64;
    new(seed: u64) { self.value = seed; }

    pub fn word(var self, n: u64) {
        self.value = ((((self.value ^ n) as u128) * 1099511628211) & 18446744073709551615) as u64;
    }

    pub fn text(var self, s: String) {
        self.word(s.len() as u64);
        var i: usize = 0;
        while i<s.len() {
            self.word(s.at(i) as u64);
            i += 1;
        }
    }

    fn representation(var self, ty: crate.value_types.ValueType) {
        self.text(ty.name);
        self.word(ty.size);
        self.word(ty.align);
        self.word(if ty.copyable {1} else {0});
        self.word(if ty.payload {1} else {0});
        self.word(if ty.explicit {1} else {0});
    }

    // A changed field can leave a nominal name intact. Include the ordered
    // storage types and the foreign adapter table once per compilation.
    pub fn environment(var self, types: Registry, items: Array<crate.modules.ModuleDecl>,
                       symbols: Array<crate.adapters.Symbol>) {
        self.word(types.instances.len() as u64);
        var i: usize = 0;
        while i<types.instances.len() {
            let item = types.instances[i];
            self.representation(item.ty);
            self.word(if item.handle {1} else {0});
            self.word(item.declaration as u64);
            if item.declaration<items.len() { self.word(items[item.declaration].node_tag as u64); }
            self.word(item.fields.len() as u64);
            var j: usize = 0;
            while j<item.fields.len() { self.representation(item.fields[j]); j += 1; }
            i += 1;
        }
        self.word(types.products.len() as u64);
        i = 0;
        while i<types.products.len() {
            let item = types.products[i];
            self.representation(item.ty);
            self.word(item.length as u64);
            self.word(if item.array {1} else {0});
            self.word(item.fields.len() as u64);
            var j: usize = 0;
            while j<item.fields.len() { self.representation(item.fields[j]); j += 1; }
            i += 1;
        }
        self.word(types.layouts.len() as u64);
        i = 0;
        while i<types.layouts.len() {
            let layout = types.layouts[i];
            self.word(layout.owner as u64);
            self.word(layout.fields.len() as u64);
            var j: usize = 0;
            while j<layout.fields.len() { self.text(layout.fields[j]); j += 1; }
            self.indices(layout.nested);
            i += 1;
        }
        self.word(symbols.len() as u64);
        i = 0;
        while i<symbols.len() {
            let symbol = symbols[i];
            self.text(symbol.name);
            self.text(symbol.library);
            self.text(symbol.symbol);
            self.text(symbol.safety);
            self.word(symbol.flags as u64);
            self.word(if symbol.is_export {1} else {0});
            i += 1;
        }
    }

    fn indices(var self, values: Array<usize>) {
        self.word(values.len() as u64);
        var i: usize = 0;
        while i<values.len() { self.word(values[i] as u64); i += 1; }
    }

    fn operand(var self, a: Node, local: bool) {
        self.word(a.kind as u64);
        self.word(a.flags as u64);
        self.word(a.slot as u64);
        self.word(a.layout as u64);
        self.word(a.declaration as u64);
        self.word(a.parameter as u64);
        self.word((a.bits & 18446744073709551615) as u64);
        self.word((a.bits >> 64) as u64);
        self.text(a.ty);
        // Local identity is the position in f.locals. In particular, names
        // synthesized for array literals embed a file offset that moves on
        // unrelated edits. Keep names on actual operands (e.g. literals).
        if !local { self.text(a.name); }
        self.word(a.children.len() as u64);
        var j: usize = 0;
        while j<a.children.len() { self.operand(a.children[j],false); j += 1; }
    }

    pub fn body(var self, function: Node, f: Builder): bool {
        self.text(function.name);
        self.word(function.flags as u64);
        self.text(f.result);
        self.word(f.result_access as u64);
        self.word(f.layout as u64);
        self.indices(f.parameters);
        self.word(f.locals.len() as u64);
        var j: usize = 0;
        while j<f.locals.len() {
            self.word(if f.temporary(j) {1} else {0});
            self.operand(f.locals[j],true);
            j += 1;
        }
        self.word(f.entry as u64);
        self.word(f.blocks.len() as u64);
        j = 0;
        while j<f.blocks.len() {
            let block = f.blocks[j];
            // Suspensions and dynamic calls can carry dependencies outside
            // the direct edge list. Always rediscover those closures.
            if block.kind==7 && (block.op==19 || block.op==20 || block.op==21) { return false; }
            self.word(block.kind as u64);
            self.word(block.op as u64);
            self.word(block.slot as u64);
            self.word(block.next as u64);
            self.word(block.other as u64);
            self.text(block.name);
            self.indices(block.ends);
            self.operand(block.target,false);
            self.word(block.args.len() as u64);
            var k: usize = 0;
            while k<block.args.len() { self.operand(block.args[k],false); k += 1; }
            j += 1;
        }
        return true;
    }
}

// One bounded snapshot per explicitly selected directory. Each record has
// eight little-endian key bytes and two local family masks. A new snapshot
// replaces the oldest records when all 128 slots have been filled.
pub class Cache {
    pub enabled: bool;
    bytes: Array<u8>;
    used: usize;
    context: u64;
    bodies: Array<u64>;
    hits: usize;
    misses: usize;
    explain: bool;
    log: String;

    new(active: bool, explain: bool, types: Registry, items: Array<crate.modules.ModuleDecl>,
        symbols: Array<crate.adapters.Symbol>) {
        var target: i32 = -1;
        if active { unsafe* { target = frontend_lira_target(); } }
        var context = Stamp.new(14695981039346656037);
        var bytes: Array<u8> = [];
        var count: i32 = -1;
        if target>=0 {
            context.word(target as u64);
            context.environment(types,items,symbols);
            bytes.reserve(1280);
            while bytes.len()<1280 { bytes.push(0); }
            unsafe* { count = frontend_lira_read(bytes); }
        }
        self.enabled = count>=0;
        self.context = context.value;
        self.bytes = bytes;
        var used: usize = 0;
        if count>0 && count<=1280 && count%10==0 { used = count as usize; }
        self.used = used;
        self.explain = explain;
        self.log = String.new("");
        let bodies: Array<u64> = [];
        self.bodies = bodies;
        self.hits = 0;
        self.misses = 0;
    }

    // Recompute the transitive closure, including helper bodies, before a
    // lookup. Shared callees are stamped once. Bound cycles by visited IDs.
    pub fn key(var self, start: usize, functions: Array<Node>, graphs: Array<Builder>, edges: Edges): u64 {
        let f = graphs[start];
        if f.parameters.len()!=1 || !f.result.equals(String.new("u64")) ||
           (!crate.semantic_match.input(f) && !crate.semantic_values.typed_input(f)) { return 0; }
        while self.bodies.len()<graphs.len() { self.bodies.push(0); }
        var ids: Array<usize> = [];
        ids.push(start);
        var total: usize = 0;
        var stamp = Stamp.new(self.context);
        var i: usize = 0;
        while i<ids.len() {
            let at = ids[i]+0;
            if at>=graphs.len() || graphs[at].blocks.len()>4096-total { return 0; }
            total += graphs[at].blocks.len();
            if self.bodies[at]==0 {
                var body = Stamp.new(14695981039346656037);
                if !body.body(functions[at],graphs[at]) { return 0; }
                self.bodies[at] = body.value;
            }
            stamp.word(self.bodies[at]);
            var j = edges.starts[at]+0;
            while j<edges.starts[at+1] {
                let child = edges.targets[j];
                if !crate.provenance.contains(ids,child) {
                    if ids.len()>=64 { return 0; }
                    ids.push(child);
                }
                j += 1;
            }
            i += 1;
        }
        return stamp.value;
    }

    // 65536 denotes a miss. Helper forwarding and service proposals always
    // run separately on the current invocation.
    pub fn lookup(var self, key: u64, name: String): usize {
        if key==0 { return 65536; }
        var pc: usize = 0;
        while pc<self.used {
            var j: usize = 0;
            while j<8 && self.bytes[pc+j]==((key >> ((j as u64)*8)) & 255) as u8 { j += 1; }
            if j==8 && self.bytes[pc+8]<64 && self.bytes[pc+9]<16 {
                self.hits += 1;
                if self.explain { self.log.append_string(crate.ir_format.fmt1("LIRA A8.4 ~ cache=hit\n",name)); }
                return (self.bytes[pc+8] as usize) + 256*(self.bytes[pc+9] as usize);
            }
            pc += 10;
        }
        self.misses += 1;
        if self.explain { self.log.append_string(crate.ir_format.fmt1("LIRA A8.4 ~ cache=miss\n",name)); }
        return 65536;
    }

    pub fn remember(var self, key: u64, logical: u8, bounds: u8) {
        if key==0 { return; }
        if self.used==1280 {
            var i: usize = 0;
            while i<1270 {
                let byte = self.bytes[i+10]+0;
                self.bytes[i] = byte;
                i += 1;
            }
            self.used = 1270;
        }
        let pc = self.used+0;
        var j: usize = 0;
        while j<8 {
            self.bytes[pc+j] = ((key >> ((j as u64)*8)) & 255) as u8;
            j += 1;
        }
        self.bytes[pc+8] = logical;
        self.bytes[pc+9] = bounds;
        self.used += 10;
    }

    pub fn publish(var self, var out: String) {
        if !self.enabled { return; }
        var stored: i32 = 1;
        if self.misses!=0 {
            while self.bytes.len()>self.used { self.bytes.pop(); }
            unsafe* { stored = frontend_lira_write(self.bytes); }
        }
        if self.explain {
            out.append_string(self.log);
            out.append_string(crate.ir_format.fmt2("LIRA A8.4 reuse hits=~ misses=~\n",number(self.hits),number(self.misses)));
            if stored==0 { out.append("LIRA A8.4 cache write skipped\n"); }
        }
    }
}
