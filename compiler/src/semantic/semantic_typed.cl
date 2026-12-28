// Specialize just the loop between the proved preheader and the original
// test. A nonnegative reduction admits a prefix bound independent of order.
use core.string.String;
use crate.semantic_schedule.Code;
use crate.flow.Builder;
use crate.hir.Node;
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.ir_body.Body;
use crate.ir_module.Module;
use crate.ir_format.{fmt1,fmt3};
use crate.ir_text.{number,decimal};
use crate.semantic_values.Sum;

// The backend stores vector elements at layout zero. Rebind every field to
// this exact physical layout. Tracked, tagged and indirect places need their
// normal projection code. LLVM alone computes padding and element stride.
fn project(var suffix: String, f: Builder, proof: Sum, m: Module, element: String,
           types: Registry, items: Array<ModuleDecl>): bool {
    let source = f.blocks[proof.projection];
    let place = source.args[0];
    let local = f.locals[place.slot];
    if !local.ty.equals(element) || local.layout!=0 || place.children.len()>17 { return false; }
    var key = crate.expressions.copy_name(element);
    var layout: usize = 0;
    var j: usize = 1;
    while j<place.children.len() {
        let field = place.children[j].slot;
        if place.children[j].kind!=2 || m.tracked(key,layout)!=0 || m.layout_drop(key,layout)!=0 { return false; }
        let owner = types.find(key);
        if owner>=types.instances.len() || field>=types.instances[owner].fields.len() { return false; }
        let kind = items[types.instances[owner].declaration].node_tag;
        if kind!=14 && kind!=15 { return false; }
        suffix.append_string(fmt1(", i32 ~",number(field)));
        key = types.field_type(owner,layout,field);
        layout = types.inner(layout,field);
        j += 1;
    }
    return key.equals(f.locals[source.target.slot].ty);
}

// Only share complete, identical code. This also distinguishes the row
// stride, field offsets, leaf width, narrowing thresholds and accumulator.
class Kernel {
    pub body: String;
    pub id: usize;
    new(body: String, id: usize) {
        self.body = crate.expressions.copy_name(body);
        self.id = id;
    }
}

pub fn select(var b: Body, var m: Module, f: Builder, functions: Array<Node>,
              graphs: Array<Builder>, types: Registry, items: Array<ModuleDecl>,
              var plan: crate.arco.Composition) {
    var kernels: Array<Kernel> = [];
    if b.ranges.len()==1 {
        var proof = Sum.new();
        crate.semantic_values.typed(f,functions,m.views,proof);
        lower(b,m,f,functions,graphs,types,items,proof,plan,kernels);
        return;
    }
    if crate.semantic.stage()<30 || !crate.semantic_values.typed_input(f) { return; }
    let sites = crate.lira.entries(f,false);
    var i: usize = 0;
    while i<sites.len() {
        var proof = Sum.new();
        crate.semantic_values.local_sum(f,functions,m.views,proof,sites[i]);
        lower(b,m,f,functions,graphs,types,items,proof,plan,kernels);
        i += 1;
    }
}

fn lower(var b: Body, var m: Module, f: Builder, functions: Array<Node>, graphs: Array<Builder>,
         types: Registry, items: Array<ModuleDecl>, proof: Sum, var plan: crate.arco.Composition,
         var kernels: Array<Kernel>) {
    if !proof.valid || !crate.provenance.contains(b.ranges,proof.access) { return; }
    let input = f.parameters[0];
    let element = crate.ir_collections.element_key(f.locals[input].ty);
    var suffix = String.new("");
    if !project(suffix,f,proof,m,element,types,items) { return; }
    let ty = f.locals[f.blocks[proof.projection].target.slot].ty;
    let width = crate.ir_types.width(ty);
    let max = crate.seal.prefix_limit(width,64);
    if max==0 { return; }
    let limit = crate.seal.prefix_limit(width,32);
    let minimum = crate.arco.narrow_minimum(m,width,suffix.len()==0,limit,b.index,functions,graphs);
    let cost: usize = if minimum==0 {352} else {704};
    let row = crate.ir_types.physical(element,0,types,items,m);
    let leaf = crate.ir_types.physical(ty,0,types,items,m);
    let outline = crate.arco.outline(b.ranges.len(),cost);
    var kernel: usize = 0;
    if outline {
        var code = Code.new(0,1);
        code.append("typed.enter:\n");
        reduction(code,proof,minimum,limit,row,suffix,leaf,true);
        var index: usize = 0;
        while index<kernels.len() && !kernels[index].body.equals(code.text) { index += 1; }
        let charge: usize = if index<kernels.len() {64} else {cost+64};
        if !plan.claim(f,proof.start,proof.continuation,proof.fragment,charge) { return; }
        if index==kernels.len() {
            let id = m.may_fault.len()+m.helpers;
            m.helpers += 1;
            kernels.push(Kernel.new(code.text,id));
            m.glue.append_string(fmt1("define internal fastcc i64 @clust.a84.sum.~(ptr %typed.data, i64 %typed.n) noinline {\n",number(id)));
            m.glue.append_string(code.text);
            m.glue.append("}\n");
        }
        kernel = kernels[index].id;
        if m.explain {
            m.explanation.append_string(fmt1("ARCO A8.4 outlined sum kernel=~\n",number(kernel)));
        }
    } else if !plan.claim(f,proof.start,proof.continuation,proof.fragment,cost) { return; }
    if proof.fragment { crate.arco.fragment(m,functions[b.index].name,proof.start,proof.continuation); }
    if proof.anchor<f.blocks.len() { crate.arco.entry(m,functions[b.index].name,proof.anchor,"total,index"); }
    if m.explain {
        m.explanation.append_string(fmt3("SEM V3 ~ bounded sum element=~ leaf=~\n",functions[b.index].name,element,ty));
    }
    // The guard covers the largest possible prefix, including the last
    // element. Keep zero-length and oversized inputs on their source paths.
    var out = Code.new(proof.start,plan.starts.len());
    out.two("b~:\n  %^typed.lp = getelementptr { ptr, i64, i64 }, ptr %a~, i32 0, i32 1\n",number(proof.start),number(input));
    out.append("  %^typed.n = load i64, ptr %^typed.lp\n");
    out.one("  %^typed.safe = icmp ule i64 %^typed.n, ~\n",decimal(max));
    out.append("  %^typed.any = icmp ne i64 %^typed.n, 0\n  %^typed.ok = and i1 %^typed.any, %^typed.safe\n");
    out.two("  br i1 %^typed.ok, label %^typed.enter, label %b~\n^typed.enter:\n  %^typed.data = load ptr, ptr %a~\n",number(proof.head),number(input));
    if outline {
        out.one("  %^typed.sum = call fastcc i64 @clust.a84.sum.~(ptr %^typed.data, i64 %^typed.n)\n",number(kernel));
    } else { reduction(out,proof,minimum,limit,row,suffix,leaf,false); }
    out.three("  store i64 %^typed.sum, ptr %l~\n  store i64 %^typed.n, ptr %l~\n  br label %b~\n",number(proof.total),number(proof.index),number(proof.head));
    b.out.append_string(out.text);
}

fn reduction(var out: Code, proof: Sum, minimum: usize, limit: u128,
             row: String, suffix: String, leaf: String, outline: bool) {
    if minimum!=0 { narrow(out,proof,minimum,limit,outline); }
    else { out.append("  br label %^typed.loop\n"); }
    out.append("^typed.loop:\n  %^typed.i = phi i64 [0, %^typed.enter], [%^typed.next, %^typed.loop]\n");
    out.append("  %^typed.total = phi i64 [0, %^typed.enter], [%^typed.sum, %^typed.loop]\n");
    out.two("  %^typed.ptr = getelementptr ~, ptr %^typed.data, i64 %^typed.i~\n",row,suffix);
    out.two("  %^typed.raw = load ~, ptr %^typed.ptr, align 1\n  %^typed.term = zext ~ %^typed.raw to i64\n",leaf,leaf);
    out.append("  %^typed.sum = add nuw i64 %^typed.total, %^typed.term\n  %^typed.next = add nuw i64 %^typed.i, 1\n");
    out.append("  %^typed.end = icmp eq i64 %^typed.next, %^typed.n\n  br i1 %^typed.end, label %^typed.done, label %^typed.loop\n^typed.done:\n");
    if outline { out.append("  ret i64 %^typed.sum\n"); }
}

// Only a directly stored u16 is eligible. The narrow loop reads the same
// elements and uses the original header to return the completed result.
fn narrow(var out: Code, proof: Sum, minimum: usize, limit: u128, outline: bool) {
    // A7 retains the A3 guard for unknown lengths. The single-compare
    // experiment did not show a robust improvement on mixed short inputs.
    if crate.semantic.stage()==26 {
        // Unsigned subtraction folds both ends into one comparison.
        // Below the minimum it wraps past the last accepted distance.
        out.two("  %^arco.distance = sub i64 %^typed.n, ~\n  %^arco.use32 = icmp ule i64 %^arco.distance, ~\n",
                                 number(minimum),decimal(limit-(minimum as u128)));
        out.append("  br i1 %^arco.use32, label %^arco.loop, label %^typed.loop\n");
    } else {
        out.two("  %^arco.enough = icmp uge i64 %^typed.n, ~\n  %^arco.fits = icmp ule i64 %^typed.n, ~\n",number(minimum),decimal(limit));
        out.append("  %^arco.use32 = and i1 %^arco.enough, %^arco.fits\n  br i1 %^arco.use32, label %^arco.loop, label %^typed.loop\n");
    }
    out.append("^arco.loop:\n  %^arco.i = phi i64 [0, %^typed.enter], [%^arco.next, %^arco.loop]\n");
    out.append("  %^arco.total = phi i32 [0, %^typed.enter], [%^arco.sum, %^arco.loop]\n");
    out.append("  %^arco.ptr = getelementptr i16, ptr %^typed.data, i64 %^arco.i\n");
    out.append("  %^arco.word = load i16, ptr %^arco.ptr, align 1\n  %^arco.term = zext i16 %^arco.word to i32\n");
    out.append("  %^arco.sum = add nuw i32 %^arco.total, %^arco.term\n  %^arco.next = add nuw i64 %^arco.i, 1\n");
    out.append("  %^arco.end = icmp eq i64 %^arco.next, %^typed.n\n  br i1 %^arco.end, label %^arco.done, label %^arco.loop\n");
    out.append("^arco.done:\n  %^arco.result = zext i32 %^arco.sum to i64\n");
    if outline { out.append("  ret i64 %^arco.result\n"); return; }
    out.three("  store i64 %^arco.result, ptr %l~\n  store i64 %^typed.n, ptr %l~\n  br label %b~\n",number(proof.total),number(proof.index),number(proof.head));
}
