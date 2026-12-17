use crate.ir_format.{fmt1,fmt2,fmt4,fmt5};
// Pool storage belongs to this activation. The logical owners remain
// empty and their normal cleanup never frees an interior pointer.
use core.string.String;
use crate.ir_body.Body;
use crate.ir_module.Module;
use crate.ir_text.number;
use crate.puro_arena.Pool;

pub fn pooled(m: Module, index: usize, pc: usize): bool {
    var i: usize = 0;
    while i<m.pools.len() {
        let p = m.pools[i];
        if p.owner==index {
            var j: usize = 0;
            while j<p.slots.len() {
                if p.slots[j].push==pc { return true; }
                j += 1;
            }
        }
        i += 1;
    }
    return false;
}

pub fn slots(var b: Body, var m: Module) {
    var i: usize = 0;
    while i<m.pools.len() {
        if m.pools[i].owner==b.index {
            let bytes = m.pools[i].bytes+0;
            if m.pools[i].stack { b.out.append_string(fmt1("  %puro.pool = alloca \x5b~ x i8], align 16\n",number(bytes))); }
            else {
                m.declare(String.new("declare ptr @realloc(ptr, i64)"));
                m.declare(String.new("declare void @free(ptr)"));
                b.out.append("  %puro.pool = alloca ptr\n  store ptr null, ptr %puro.pool\n");
            }
            var j: usize = 0;
            while j<m.pools[i].slots.len() {
                let slot = m.pools[i].slots[j];
                b.out.append_string(fmt1("  %puro.view~ = alloca { ptr, i64, i64 }\n",number(slot.root)));
                j += 1;
            }
        }
        i += 1;
    }
}

fn bind(var b: Body, p: Pool, pc: usize, unwind: usize) {
    var j: usize = 0;
    while j<p.slots.len() {
        let s = p.slots[j];
        j += 1;
        let root = s.root;
        if s.def==pc { b.out.append_string(fmt1("  store { ptr, i64, i64 } zeroinitializer, ptr %puro.view~\n",number(root))); }
        if s.push!=pc { continue; }
        let old = b.tmp(fmt1("load ptr, ptr %puro.view~",number(root)));
        let first = b.tmp(fmt1("icmp eq ptr ~, null",old));
        b.out.append_string(fmt4("  br i1 ~, label %pool_bind~, label %pool_ready~\npool_bind~:\n",first,number(pc),number(pc),number(pc)));
        var base = String.new("%puro.pool");
        if !p.stack {
            let current = b.tmp(String.new("load ptr, ptr %puro.pool"));
            let missing = b.tmp(fmt1("icmp eq ptr ~, null",current));
            b.out.append_string(fmt4("  br i1 ~, label %pool_new~, label %pool_active~\npool_new~:\n",missing,number(pc),number(pc),number(pc)));
            let ptr = b.tmp(fmt1("call ptr @realloc(ptr null, i64 ~)",number(p.bytes)));
            let failed = b.tmp(fmt1("icmp eq ptr ~, null",ptr));
            b.out.append_string(fmt5("  store ptr ~, ptr %puro.pool\n  br i1 ~, label %b~, label %pool_active~\npool_active~:\n",ptr,failed,number(unwind),number(pc),number(pc)));
            base = b.tmp(String.new("load ptr, ptr %puro.pool"));
        }
        let data = b.tmp(fmt2("getelementptr i8, ptr ~, i64 ~",base,number(s.offset)));
        let desc = b.tmp(fmt1("insertvalue { ptr, i64, i64 } zeroinitializer, ptr ~, 0",data));
        let ready = b.tmp(fmt2("insertvalue { ptr, i64, i64 } ~, i64 ~, 2",desc,number(s.capacity)));
        b.out.append_string(fmt4("  store { ptr, i64, i64 } ~, ptr %puro.view~\n  br label %pool_ready~\npool_ready~:\n",ready,number(root),number(pc),number(pc)));
    }
}

pub fn prepare(var b: Body, m: Module, pc: usize, unwind: usize) {
    let owner = b.index+0;
    var i: usize = 0;
    while i<m.pools.len() {
        if m.pools[i].owner==owner { bind(b,m.pools[i],pc,unwind); }
        i += 1;
    }
}

pub fn retire(var b: Body, m: Module) {
    var i: usize = 0;
    while i<m.pools.len() {
        if m.pools[i].owner==b.index && !m.pools[i].stack {
            let ptr = b.tmp(String.new("load ptr, ptr %puro.pool"));
            b.out.append_string(fmt1("  call void @free(ptr ~)\n",ptr));
        }
        i += 1;
    }
}
