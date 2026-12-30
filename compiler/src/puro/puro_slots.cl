// M10. A bounded slab for small owned snapshots of models stored in arrays.
// The vector descriptor keeps its exact logical capacity. A slot remains
// stable even if the surrounding array moves. The pointer range identifies
// storage on drop and growth, including moves between different model types.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.nominals.Registry;
use crate.ir_format.fmt1;
use crate.ir_module.Module;
use crate.puro_graph.method;
use crate.provenance.contains;

pub fn select(var m: Module, functions: Array<Node>, graphs: Array<Builder>, types: Registry) {
    // Limit this choice to a model for which a temporary has been proven
    // and a normal array push of the same owning type exists in the module.
    var rows: Array<usize> = [];
    for lease in m.storage.leases {
        if lease.path==0 { continue; }
        let f = graphs[lease.owner];
        let key = f.locals[f.blocks[lease.def].target.slot].ty;
        let owner = types.find(key);
        if owner>=types.instances.len() || contains(rows,owner) { continue; }
        var i: usize = 0;
        while i<graphs.len() {
            let g = graphs[i];
            if method(functions[i].name)==1 && g.parameters.len()==2 &&
               g.locals[g.parameters[1]].ty.equals(key) && g.locals[g.parameters[1]].layout==0 {
                rows.push(owner);
                if m.explain {
                    m.explanation.append_string(fmt1("PURO ~ M10 owned byte slots 64 x 128\n",key));
                }
                break;
            }
            i += 1;
        }
    }
    if crate.puro_models.stage()>=13 && !m.bounded_output {
        var i: usize = 0;
        while i<graphs.len() {
            let id = i+0;
            i += 1;
            if !crate.puro_models.allowed(m,id,64) { continue; }
            for k in graphs[id].blocks {
                if k.kind!=7 || k.op!=8 || method(functions[k.slot].name)!=1 { continue; }
                let owner = crate.seal.inserted_model(m,graphs[k.slot],types);
                if owner>=types.instances.len() || contains(rows,owner) { continue; }
                let key = types.instances[owner].ty.name;
                if !crate.arco.persistent_model(m,graphs,key) { continue; }
                rows.push(owner);
                if m.explain {
                    m.explanation.append_string(fmt1("PURO ~ M10 persistent byte slots 64 x 128\n",key));
                }
            }
        }
    }
    if rows.len()==0 { return; }
    m.storage.rows = rows;
    m.declare(String.new("declare void @free(ptr)"));
    m.declare(String.new("declare ptr @realloc(ptr, i64)"));
    m.declare(String.new("declare i64 @llvm.cttz.i64(i64, i1 immarg)"));
    // A one bit denotes a free slot. Publish only after the final use.
    // A failed claim, exhaustion or an oversized payload takes the existing
    // heap path immediately. There is no waiting loop or thread-local owner.
    m.body.append("@clust.slots.data = internal global [8192 x i8] zeroinitializer, align 128\n");
    m.body.append("@clust.slots.free = internal global i64 -1, align 8\n");
    m.body.append("\n");
    m.body.append("define internal i64 @clust.slots.offset(ptr %p) alwaysinline {\n");
    m.body.append("  %s = ptrtoint ptr @clust.slots.data to i64\n");
    m.body.append("  %x = ptrtoint ptr %p to i64\n");
    m.body.append("  %offset = sub i64 %x, %s\n");
    m.body.append("  ret i64 %offset\n");
    m.body.append("}\n");
    m.body.append("\n");
    m.body.append("define internal void @clust.slots.drop(ptr %p) alwaysinline {\n");
    m.body.append("entry:\n");
    m.body.append("  %offset = call i64 @clust.slots.offset(ptr %p)\n");
    m.body.append("  %small = icmp ult i64 %offset, 8192\n");
    m.body.append("  br i1 %small, label %slots.release, label %heap\n");
    m.body.append("slots.release:\n");
    m.body.append("  %index = lshr i64 %offset, 7\n");
    m.body.append("  %mask = shl i64 1, %index\n");
    m.body.append("  %old = atomicrmw or ptr @clust.slots.free, i64 %mask release, align 8\n");
    m.body.append("  ret void\n");
    m.body.append("heap:\n");
    m.body.append("  %empty = icmp eq ptr %p, null\n");
    m.body.append("  br i1 %empty, label %end, label %dispose\n");
    m.body.append("dispose:\n");
    m.body.append("  call void @free(ptr %p)\n");
    m.body.append("  br label %end\n");
    m.body.append("end:\n");
    m.body.append("  ret void\n");
    m.body.append("}\n");
    m.body.append("\n");
    m.body.append("define internal ptr @clust.slots.take(i64 %n) alwaysinline {\n");
    m.body.append("entry:\n");
    m.body.append("  %tiny = icmp ule i64 %n, 128\n");
    m.body.append("  br i1 %tiny, label %check, label %slots.fallback\n");
    m.body.append("check:\n");
    m.body.append("  %bits = load atomic i64, ptr @clust.slots.free monotonic, align 8\n");
    m.body.append("  %busy = icmp eq i64 %bits, 0\n");
    m.body.append("  br i1 %busy, label %slots.fallback, label %try\n");
    m.body.append("try:\n");
    m.body.append("  %prev = sub i64 %bits, 1\n");
    m.body.append("  %after = and i64 %bits, %prev\n");
    m.body.append("  %pair = cmpxchg ptr @clust.slots.free, i64 %bits, i64 %after acquire monotonic, align 8\n");
    m.body.append("  %won = extractvalue { i64, i1 } %pair, 1\n");
    m.body.append("  br i1 %won, label %slots.found, label %slots.fallback\n");
    m.body.append("slots.found:\n");
    m.body.append("  %index = call i64 @llvm.cttz.i64(i64 %bits, i1 true)\n");
    m.body.append("  %off = shl i64 %index, 7\n");
    m.body.append("  %ptr = getelementptr i8, ptr @clust.slots.data, i64 %off\n");
    m.body.append("  ret ptr %ptr\n");
    m.body.append("slots.fallback:\n");
    m.body.append("  %data = call ptr @realloc(ptr null, i64 %n)\n");
    m.body.append("  ret ptr %data\n");
    m.body.append("}\n");
}
