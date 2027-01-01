mod puro_models;
mod puro_lifetimes;
mod puro_text;
mod puro_digits;
mod puro_slots;
mod puro_demand;
mod puro_frames;
mod puro_search;
mod puro_scan;
mod puro_bytes;
mod puro_tuples;
mod puro_proof;
mod puro_reduce;
mod puro_identity;
mod puro_fields;
mod puro_ranges;
mod puro_graph;
mod puro_regions;
mod ir_regions;
mod puro_views;
mod puro_stream;
mod puro_columns;
mod ir_columns;
mod puro_arena;
mod ir_pool;
mod puro_network;
mod puro_conditional;
mod puro_trials;
mod puro_packed;
mod semantic;
mod semantic_cache;
mod semantic_typed;
mod semantic_bounds;
mod semantic_helpers;
mod semantic_values;
mod lira;
mod seal;
mod seal_buffers;
mod seal_calls;
mod frontier;
mod ir_buffers;
mod arco;
mod semantic_schedule;
mod semantic_incremental;
mod semantic_dense;
mod semantic_simd;
mod semantic_records;
mod semantic_match;
mod semantic_fold;
mod puro;
mod ir_reads;
mod ir_abi;
mod ir_worker;
mod ir_glue;
mod ir_shared;
mod ir_composite;
mod ir_fields;
mod ir_partial;
mod ir_weak;
mod ir_string;
mod ir_loops;
mod ir_frames;
mod ir_names;
mod ir_aliases;
mod ir_copy;
mod ir_cleanup;
mod ir_collections;
mod ir_body;
mod ir_effects;
mod ir_emit;
mod ir_expr;
mod ir_atomics;
mod ir_foreign;
mod ir_format;
mod ir_math;
mod ir_module;
mod ir_output;
mod ir_runtime;
mod ir_text;
mod ir_types;
mod ir_values;
mod initialize;
mod validation;
mod adapters;
mod suspension;
mod linked_tasks;
mod decimal;
mod construction_state;
mod live;
mod returns;
mod provenance;
mod cleanup_loans;
mod aggregates;
mod alphabet;
mod attributes;
mod bundle;
mod calls;
mod captures;
mod cells;
mod claims;
mod closures;
mod constants;
mod cursor;
mod diagnostic;
mod disk;
mod environment;
mod exits;
mod expressions;
mod flow;
mod functions;
mod hir;
mod instantiation;
mod integer;
mod io_calls;
mod atomics;
mod iteration;
mod layout;
mod lexer;
mod loader;
mod modes;
mod modules;
mod nominals;
mod poly_types;
mod reachability;
mod shared_calls;
mod signatures;
mod source;
mod structure;
mod type_layout;
mod types;
mod value_types;
mod visibility;

// Each case starts with a valid one-parameter body and damages one
// property. Include unreachable blocks and the error edge of evaluation.
use core.string.String;
use crate.source.Span;
use crate.flow.{Builder,Block};
use crate.hir.Node;

fn test(index: usize): str {
    let span = Span.new(0,0,1);
    let types = crate.nominals.Registry.new(crate.constants.Values.new());
    let items: Array<crate.modules.ModuleDecl> = [];
    var function = Node.new(1,span);
    function.slot = 1;
    let functions: Array<Node> = [function];
    var graph = Builder.new();
    var local = Node.new(2,span);
    local.ty = String.new("i32");
    graph.locals.push(local);
    graph.owners.push(0);
    graph.fields.push(0);
    graph.parameters.push(0);
    var input = Block.new(span);
    input.kind = 7;
    input.next = 1;
    input.other = 2;
    input.op = 8;
    input.target = Node.new(2,span);
    input.args.push(Node.new(1,span));
    var finish = Block.new(span);
    finish.kind = 2;
    finish.target = Node.new(1,span);
    var cleanup = Block.new(span);
    cleanup.kind = 5;
    cleanup.ends.push(0);
    cleanup.next = 3;
    var panic = Block.new(span);
    panic.kind = 1;
    if index==9 { input.next=4; }
    if index==10 { input.other=18446744073709551615; }
    if index==11 { finish.target.slot=1; }
    if index==12 { input.args[0].slot=1; }
    if index==13 { cleanup.ends.push(1); }
    if index==14 { input.target.slot=1; }
    if index==15 { input.target.children.push(Node.new(1,span)); }
    if index==16 { input.target.children.push(Node.new(2,span)); }
    if index==17 { input.slot=1; }
    if index==18 { input.args.pop(); }
    if index==19 { input.op=19;input.slot=1; }
    if index==20 { input.op=19;input.args.clear(); }
    if index==21 { input.op=20;input.name=String.new("bad"); }
    if index==22 { input.op=6; }
    if index==23 { input.op=2; }
    if index==24 { input.op=0; }
    if index==25 { input.other=3;cleanup.next=4; }
    if index==26 { input.kind=4;input.target=Node.new(1,span);input.other=4; }
    if index==27 { graph.locals[0].flags=1;input.target.children.push(Node.new(1,span)); }
    if index>=28 && index<35 {
        input.op = 20;
        input.args.push(Node.new(1,span));
        input.name = String.new("0,0");
        if index==29 { input.name = String.new("0,1"); }
        if index==30 { input.name = String.new(",0"); }
        if index==31 { input.name = String.new("0,"); }
        if index==32 { input.name = String.new("0,,0"); }
        if index==33 { input.name = String.new("0,18446744073709551616"); }
        if index==34 { input.name = String.new("0,1a"); }
    }
    if index>=35 {
        var pointer = Node.new(2,span);
        pointer.ty = if index==38 {String.new("*falsei32")} else {String.new("*truei32")};
        graph.locals.push(pointer);
        graph.owners.push(0);
        graph.fields.push(0);
        input.op = 21;
        input.name = String.new("atomic_compare_exchange");
        input.slot = 4+2*8;
        input.args[0].slot = 1;
        input.args.push(Node.new(1,span));
        input.args.push(Node.new(1,span));
        if index==36 { input.slot = 3+2*8; }
        if index==37 { input.args.pop(); }
        if index==39 { input.args[2].slot = 1; }
        if index==40 { input.target.slot = 1; }
        if index==41 { input.name=String.new("atomic_fence");input.args.clear();input.slot=1; }
        if index==42 { input.name=String.new("atomic_store");input.args.pop();input.slot=3; }
    }
    graph.blocks.push(input);
    graph.blocks.push(finish);
    graph.blocks.push(cleanup);
    graph.blocks.push(panic);
    if index==1 { graph.blocks.clear(); }
    if index==2 { graph.parameters.push(0); }
    if index==3 { graph.parameters[0]=1; }
    if index==4 { graph.owners.clear(); }
    if index==5 { graph.parents[0]=1; }
    if index==6 { graph.parents.push(2);graph.construction.push(false); }
    if index==7 { graph.owners[0]=1; }
    if index==8 { graph.fields.pop(); }
    return crate.structure.problem(graph,functions,types,items);
}

fn expected(index: usize): str {
    if index==0 || index==27 || index==28 { return ""; }
    if index==35 { return ""; }
    if index==36 || index==37 || index==41 { return "invalid MIR atomic operation or ordering"; }
    if index==38 { return "invalid MIR atomic address"; }
    if index==39 { return "invalid MIR atomic input"; }
    if index==40 { return "invalid MIR atomic width"; }
    if index==42 { return "invalid MIR atomic result"; }
    if index>=29 { return "invalid MIR indirect call target"; }
    if index<=3 { return "invalid MIR entry or local index"; }
    if index<=8 { return "invalid MIR cleanup or effect table"; }
    if index<=12 || index>=25 { return "invalid MIR successor or operand index"; }
    if index==13 { return "invalid MIR storage boundary"; }
    if index==14 { return "invalid MIR destination"; }
    if index<=16 || index==23 { return "invalid MIR place projection"; }
    if index==17 { return "invalid MIR call target"; }
    if index==18 { return "invalid MIR call arity"; }
    if index==19 { return "invalid MIR spawn target"; }
    if index==20 { return "invalid MIR spawn ownership or signature"; }
    if index==21 { return "invalid MIR indirect call target"; }
    return "invalid MIR operation arguments";
}

// One owning parameter crosses a call, a move or a partial move. The
// return edge transfers the destination. Unwind has no destination.
fn exit_case(index: usize, root: usize): usize {
    let span = Span.new(0,0,1);
    var types = crate.nominals.Registry.new(crate.constants.Values.new());
    let items: Array<crate.modules.ModuleDecl> = [];
    let owner = types.handle(String.new("i32"));
    var graph = Builder.new();
    var i: usize = 0;
    while i<=root+1 {
        var local = Node.new(2,span);
        local.ty = if i>=root {crate.expressions.copy_name(owner.name)} else {String.new("usize")};
        if index==6 && i==root { local.flags = 1; }
        graph.locals.push(local);
        graph.owners.push(0);
        graph.fields.push(0);
        i += 1;
    }
    graph.parameters.push(root);
    var block = Block.new(span);
    block.kind = 7;
    block.op = 1;
    block.next = 1;
    block.other = 2;
    block.target = Node.new(2,span);
    block.target.slot = root+1;
    var arg = Node.new(1,span);
    arg.slot = root;
    var finish = Block.new(span);
    finish.kind = 2;
    finish.target = Node.new(1,span);
    finish.target.slot = root+1;
    var cleanup = Block.new(span);
    cleanup.kind = 5;
    cleanup.ends.push(root);
    cleanup.next = 3;
    var panic = Block.new(span);
    panic.kind = 1;
    if index==1 { cleanup.ends.clear(); }
    if index==2 { finish.target = Node.new(3,span); }
    if index==3 { block.op=8;cleanup.ends.clear(); }
    if index==4 { block.op=3;arg.kind=2; }
    if index==5 { block.op=3;arg.kind=2;arg.children.push(Node.new(2,span)); }
    if index==6 { cleanup.ends.clear(); }
    if index==7 { block.op=20;block.args.push(Node.new(3,span));cleanup.ends.clear(); }
    if index==8 { block.op=19;cleanup.ends.clear(); }
    if index==9 { block.kind=4;block.next=2;block.other=3; }
    if index==10 { block.kind=4;block.next=0;block.other=2; }
    block.args.push(arg);
    graph.blocks.push(block);
    graph.blocks.push(finish);
    graph.blocks.push(cleanup);
    graph.blocks.push(panic);
    return crate.exits.leaked(graph,types,items);
}

fn exit_expectation(index: usize): usize {
    if index==1 || index==8 || index==9 { return 3; }
    if index==2 || index==5 { return 1; }
    return 4;
}

fn call_case(index: usize): str {
    let span = Span.new(0,0,1);
    let types = crate.nominals.Registry.new(crate.constants.Values.new());
    let items: Array<crate.modules.ModuleDecl> = [];
    var source = Builder.new();
    var local = Node.new(2,span);
    local.ty = if index==9 || index==10 {String.new("Task<i32>")} else {String.new("i32")};
    if index==3 { local.flags = 4; }
    if index==4 || index==6 || index==10 { local.flags = 1; }
    if index==5 { local.flags = 2; }
    source.locals.push(local);
    var target = Builder.new();
    var parameter = Node.new(2,span);
    if index<=1 { parameter.flags = 1; }
    if index>=2 && index<=5 { parameter.flags = 2; }
    target.locals.push(parameter);
    target.parameters.push(if index==7 {1} else {0});
    var call = Block.new(span);
    call.op = if index==6 {19} else {8};
    var argument = Node.new(if index==0 || (index>=2 && index<=5) || index==8 {2} else {1},span);
    if index==4 || index==5 { argument.children.push(Node.new(1,span)); }
    call.args.push(argument);
    if index>=9 {
        call.args.push(Node.new(1,span));
        if crate.structure.repeated(source,call,types,items) { return "duplicate"; }
        return "";
    }
    return crate.structure.convention(source,call,target);
}

fn call_expectation(index: usize): str {
    if index==1 || index==8 { return "MIR call changes ownership/borrow ABI"; }
    if index==2 || index==4 { return "MIR call upgrades readonly access to mutable"; }
    if index==6 { return "invalid MIR spawn ownership or signature"; }
    if index==7 { return "invalid MIR callee parameter"; }
    if index==9 { return "duplicate"; }
    return "";
}

// The second definition has a greater block ID than either use. A
// replacement changes the normal edge, but the old value is still
// available to cleanup if evaluation fails. A back edge can reach
// the same replacement with either earlier definition.
fn view(slot: usize, dereference: bool): Node {
    let span = Span.new(0,0,1);
    var place = Node.new(2,span);
    place.slot = slot;
    if dereference { place.children.push(Node.new(1,span)); }
    return place;
}

fn binding(root: usize, holder: usize, normal: usize, unwind: usize): Block {
    let span = Span.new(0,0,1);
    var block = Block.new(span);
    block.kind = 7;
    block.op = 4;
    block.target = view(holder,false);
    block.args.push(view(root,root==holder));
    block.next = normal;
    block.other = unwind;
    return block;
}

fn provenance_case(index: usize, holder: usize): bool {
    let span = Span.new(0,0,1);
    var body = Builder.new();
    while body.locals.len()<=holder {
        var local = Node.new(2,span);
        local.ty = String.new("i32");
        if body.locals.len()==holder { local.flags = 2; }
        body.locals.push(local);
    }
    body.blocks.push(binding(0,holder,1,5));
    var branch = Block.new(span);
    branch.kind = if index==0 || index==1 {3} else {4};
    branch.next = 4;
    branch.other = 2;
    if branch.kind==4 { branch.target = Node.new(3,span); }
    body.blocks.push(branch);
    var i: usize = 0;
    while i<2 {
        var read = Block.new(span);
        read.kind = 7;
        read.op = 2;
        read.target = view(2,false);
        read.args.push(view(holder,true));
        read.next = 5;
        read.other = 5;
        body.blocks.push(read);
        i += 1;
    }
    let repeat = index>=4;
    body.blocks.push(binding(if index==6 {holder} else {1},holder,if repeat {1} else {2},3));
    var end = Block.new(span);
    end.kind = 1;
    body.blocks.push(end);
    let summaries: Array<crate.returns.Fact> = [];
    let types = crate.nominals.Registry.new(crate.constants.Values.new());
    let items: Array<crate.modules.ModuleDecl> = [];
    let loans = crate.provenance.Flow.new(body,summaries,summaries,types,items);
    let id: usize = if index==1 || index==3 || index==5 {3} else {2};
    let path = view(holder,true);
    let access = loans.resolve(id,path);
    if index==6 { return crate.provenance.contains(loans.origins[1].parents,1); }
    if index==0 || index==1 || index==3 {
        let expected: usize = if index==0 {1} else {0};
        return access.places.len()==1 && access.places[0].slot==expected &&
               access.ancestors.len()==1 && access.ancestors[0]==expected;
    }
    return access.places.len()==2 && access.places[0].slot==0 && access.places[1].slot==1 &&
           access.parents.len()==2 && access.ancestors.len()==0;
}

fn abi(index: usize): bool {
    let span = Span.new(0,0,1);
    var types = crate.nominals.Registry.new(crate.constants.Values.new());
    let items: Array<crate.modules.ModuleDecl> = [];
    var caller = Builder.new();
    var callee = Builder.new();
    var parameter = Node.new(2,span);
    parameter.ty = if index==1 {String.new("bool")} else {String.new("i32")};
    if index==3 { parameter.layout = 1; }
    callee.locals.push(parameter);
    callee.parameters.push(0);
    callee.result = if index==2 {String.new("u32")} else {String.new("i32")};
    var local = Node.new(2,span);
    local.ty = String.new("i32");
    caller.locals.push(local);
    var call = Block.new(span);
    call.op = 8;
    call.target = Node.new(2,span);
    if index>=4 {
        call.op = 20;
        var ty = crate.types.SyntaxNode.new(3,crate.loader.site(span));
        ty.children.push(crate.captures.named(1,String.new("i32"),span));
        ty.children.push(crate.captures.named(1,String.new("i32"),span));
        let fields: Array<crate.value_types.ValueType> = [crate.value_types.primitive(ty.children[0]),crate.value_types.primitive(ty.children[1])];
        let value = types.register(ty,fields);
        var function = Node.new(3,span);
        function.ty = if index==5 {String.new("i32")} else {crate.expressions.copy_name(value.name)};
        if index==6 { call.slot = 1; }
        call.args.push(function);
    }
    call.args.push(Node.new(1,span));
    if index>=4 {
        let message = crate.structure.indirect(caller,call,types);
        if index==5 { return message=="invalid MIR indirect call operand"; }
        if index==6 { return message=="MIR indirect call effect differs from callable type"; }
        if message!="" { return false; }
    }
    let error = crate.structure.signature(caller,call,callee,types,items);
    if index==1 || index==3 { return error=="MIR call argument type mismatch"; }
    if index==2 { return error=="MIR call result type mismatch"; }
    return error=="";
}

// The old destination survives only along the unwind edge. Exercise the
// last bit of one word and the first bit of the next word independently.
fn suspension_case(index: usize, slot: usize): bool {
    let span = Span.new(0,0,1);
    var graph = Builder.new();
    var drops: Array<bool> = [];
    while graph.locals.len()<=slot {
        var local = Node.new(2,span);
        local.ty = if index==1 || index==2 {String.new("*falsei32")} else {String.new("i32")};
        if index==4 || index==5 { local.flags = 1; }
        graph.locals.push(local);
        drops.push(false);
    }
    var call = Block.new(span);
    call.kind = 7;
    call.op = 8;
    // A direct call can return a proven view into its caller. A task
    // result cannot install a view into the completed child's storage.
    if index==4 {
        call.op = 5;
        call.name = String.new("task_join");
    }
    call.target = Node.new(2,span);
    call.target.slot = slot;
    if index==3 { call.target.children.push(Node.new(2,span)); }
    call.next = 1;
    call.other = 2;
    graph.blocks.push(call);
    var success = Block.new(span);
    success.kind = 2;
    success.target = Node.new(1,span);
    success.target.slot = slot;
    graph.blocks.push(success);
    var unwind = Block.new(span);
    unwind.kind = if index==1 {1} else {2};
    unwind.target = Node.new(if index==1 {0} else {1},span);
    unwind.target.slot = slot;
    graph.blocks.push(unwind);
    var live = crate.live.Liveness.new();
    live.analyze(graph,drops);
    var evidence = crate.suspension.Evidence.new();
    var errors: Array<crate.diagnostic.Diagnostic> = [];
    let types = crate.nominals.Registry.new(crate.constants.Values.new());
    let items: Array<crate.modules.ModuleDecl> = [];
    crate.suspension.capture(graph,7,0,live,types,items,evidence,errors);
    if index>=2 && index<=4 { return errors.len()==1 && errors[0].code=="E0950" && evidence.frames.len()==0; }
    if errors.len()!=0 || evidence.frames.len()!=1 { return false; }
    let frame = evidence.frames[0];
    return frame.function==7 && frame.block==0 && frame.retained.len()==slot/64+1 &&
        ((frame.retained[slot/64] >> (slot%64)) & 1)==(if index==1 {0} else {1});
}

fn metadata(index: usize): bool {
    var result = crate.returns.Fact.new(false);
    result.readonly = true;
    result.add(view(0,false));
    var proposed = crate.returns.Fact.new(false);
    proposed.readonly = index!=1;
    proposed.add(view(if index==2 {1} else {0},false));
    if index==3 { proposed.bind(view(1,false),view(0,false)); }
    var write = crate.returns.Fact.new(false);
    write.bind(view(0,false),view(1,false));
    var publication = crate.returns.Fact.new(false);
    if index!=4 { publication.bind(view(0,false),view(if index==5 {0} else {1},false)); }
    let effects: Array<bool> = [true];
    var supplied: Array<bool> = [index!=6];
    if index==7 { supplied.clear(); }
    let results: Array<crate.returns.Fact> = [result];
    let expected: Array<crate.returns.Fact> = [proposed];
    let writes: Array<crate.returns.Fact> = [write];
    let published: Array<crate.returns.Fact> = [publication];
    return crate.validation.contracts(results,writes,effects,expected,published,supplied)==(index==0);
}

fn index_guard(index: usize): bool {
    let span = Span.new(0,0,1);
    var graph = Builder.new();
    var definitions: Array<usize> = [];
    while graph.locals.len()<5 {
        graph.locals.push(Node.new(2,span));
        definitions.push(0);
    }
    var a = view(0,false);
    var b = view(0,false);
    var left = Node.new(4,span);
    left.slot = 3;
    a.children.push(left);
    var right = Node.new(4,span);
    right.slot = if index==1 {3} else {4};
    b.children.push(right);
    graph.blocks.push(binding(0,1,1,3));
    graph.blocks.push(binding(0,2,2,3));
    var call = Block.new(span);
    call.kind = 7;
    call.op = if index==2 {20} else {8};
    call.args.push(view(if index==3 {0} else {1},true));
    call.args.push(view(2,true));
    graph.blocks.push(call);
    var evidence = crate.suspension.Evidence.new();
    let guarded = crate.validation.guarded(graph,definitions,0,1,a,b,7,evidence);
    if index!=0 { return !guarded && evidence.guards.len()==0; }
    if !guarded || evidence.guards.len()!=1 { return false; }
    let guard = evidence.guards[0];
    return guard.function==7 && guard.call==2 && guard.first==0 && guard.second==1 &&
           guard.left.slot==3 && guard.right.slot==4;
}

// Physical block numbers deliberately differ from the execution order.
// A rejected overlap must not reserve the disjoint prefix or the exit.
fn composition(): bool {
    let span = Span.new(0,0,1);
    var f = Builder.new();
    let next: Array<usize> = [3,4,1,2,5,6];
    var i: usize = 0;
    while i<next.len() {
        var jump = Block.new(span);
        jump.kind = 3;
        jump.next = next[i];
        f.blocks.push(jump);
        i += 1;
    }
    var end = Block.new(span);
    end.kind = 2;
    f.blocks.push(end);
    var covered: Array<bool> = [];
    if !crate.seal.reserve(f,2,4,covered) || covered.len()!=7 { return false; }
    if crate.seal.reserve(f,2,4,covered) || crate.seal.reserve(f,0,1,covered) { return false; }
    if !crate.seal.reserve(f,0,2,covered) || !crate.seal.reserve(f,4,6,covered) { return false; }
    i = 0;
    while i<6 {
        if !covered[i] { return false; }
        i += 1;
    }
    return !covered[6];
}

fn main(): i32 {
    if !composition() { return 195; }
    var i: usize = 0;
    while i<28 {
        if test(i)!=expected(i) { return (i+1) as i32; }
        i += 1;
    }
    let roots: Array<usize> = [0,63,64,127,128];
    i = 0;
    while i<roots.len() {
        var j: usize = 0;
        while j<11 {
            if exit_case(j,roots[i])!=exit_expectation(j) { return (29+i*11+j) as i32; }
            j += 1;
        }
        i += 1;
    }
    i = 0;
    while i<12 {
        if call_case(i)!=call_expectation(i) { return (84+i) as i32; }
        i += 1;
    }
    let holders: Array<usize> = [3,63,64,127,128];
    i = 0;
    while i<holders.len() {
        var j: usize = 0;
        while j<7 {
            if !provenance_case(j,holders[i]) { return (96+i*7+j) as i32; }
            j += 1;
        }
        i += 1;
    }
    i = 28;
    while i<43 {
        if test(i)!=expected(i) { return (103+i) as i32; }
        i += 1;
    }
    i = 0;
    while i<7 {
        if !abi(i) { return (138+i) as i32; }
        i += 1;
    }
    i = 0;
    while i<roots.len() {
        var j: usize = 0;
        while j<5 {
            if !suspension_case(j,roots[i]) { return (145+5*i+j) as i32; }
            j += 1;
        }
        if !suspension_case(5,roots[i]) { return 196; }
        i += 1;
    }
    i = 0;
    while i<8 {
        if !metadata(i) { return (170+i) as i32; }
        i += 1;
    }
    i = 0;
    while i<4 {
        if !index_guard(i) { return (178+i) as i32; }
        i += 1;
    }
    return physical_checks();
}

fn expression(op: str, bits: u128): Builder {
    let span = Span.new(0,0,1);
    var graph = Builder.new();
    graph.entry = 0;
    var arg = Node.new(2,span);
    arg.ty = String.new("u64");
    graph.locals.push(arg);
    graph.parameters.push(0);
    var block = Block.new(span);
    block.kind = 7;
    block.op = 6;
    block.name = String.new(op);
    block.next = 1;
    block.other = 2;
    block.target = Node.new(2,span);
    block.args.push(Node.new(1,span));
    var literal = Node.new(3,span);
    literal.ty = String.new("u64");
    literal.bits = bits;
    block.args.push(literal);
    graph.blocks.push(block);
    var finish = Block.new(span);
    finish.kind = 2;
    finish.target = Node.new(1,span);
    graph.blocks.push(finish);
    var unwind = Block.new(span);
    unwind.kind = 1;
    graph.blocks.push(unwind);
    return graph;
}

fn physical_checks(): i32 {
    let baseline = expression("+",7);
    let valid = expression("+",7);
    let corrupt = expression("-",7);
    if !crate.puro_proof.equivalent(baseline,valid,2) { return 182; }
    if crate.puro_proof.equivalent(baseline,corrupt,8192) { return 183; }
    if crate.puro_proof.equivalent(baseline,expression("+",8),8192) { return 184; }
    if crate.puro_proof.equivalent(baseline,valid,1) { return 185; }
    var broken = expression("+",7);
    broken.blocks[0].next = 4;
    if crate.puro_proof.equivalent(baseline,broken,8192) { return 186; }
    var a = crate.puro_columns.Column.new(1,2);
    var b = crate.puro_columns.Column.new(1,2);
    a.loads.push(crate.puro_columns.Access.new(9,3,1));
    b.loads.push(crate.puro_columns.Access.new(9,3,0));
    if crate.puro_columns.same(a,b) { return 187; }
    var plan = crate.ir_module.Module.new();
    plan.mode = 2;
    plan.frames.shared = true;
    plan.forward.push(crate.puro_regions.Use.new(1,2,3,1));
    plan.regions.push(crate.puro_regions.Region.new(1,0,2,3,6,0,4));
    plan.bytes.push(3);
    plan.logical.push(1);
    plan.bounds.push(3);
    plan.turns.push(1);
    plan.columns.push(a);
    plan.packed.push(0);
    if !crate.puro_proof.equivalent(baseline,corrupt,8192) { crate.ir_abi.reject(plan); }
    if plan.frames.shared || plan.mode!=0 || plan.forward.len()!=0 || plan.regions.len()!=0 || plan.bytes.len()!=0 || plan.logical.len()!=0 || plan.bounds.len()!=0 || plan.turns.len()!=0 ||
       plan.columns.len()!=0 || plan.packed.len()!=0 { return 188; }
    var choices: Array<crate.puro_search.Candidate> = [];
    choices.push(crate.puro_search.Candidate.new(0,4,8));
    choices.push(crate.puro_search.Candidate.new(0,3,8));
    choices.push(crate.puro_search.Candidate.new(1,2,5));
    // Equal benefits favor the lowest capacity before candidate order.
    if crate.puro_search.choose(choices,4)!=2 { return 189; }
    if crate.puro_search.choose(choices,5)!=6 { return 190; }
    if crate.puro_search.choose(choices,1)!=0 { return 191; }
    var slots: Array<crate.puro_arena.Slot> = [];
    var x = crate.puro_arena.Slot.new(0,0,0,128,1024);
    var y = crate.puro_arena.Slot.new(1,1,1,128,1024);
    var z = crate.puro_arena.Slot.new(2,2,2,128,1024);
    let first: Array<bool> = [true,true,false];
    let second: Array<bool> = [false,true,true];
    let third: Array<bool> = [false,false,true];
    x.live = first;
    y.live = second;
    z.live = third;
    slots.push(x);
    slots.push(y);
    slots.push(z);
    var pool = crate.puro_arena.Pool.new(0);
    crate.puro_arena.choose(slots,2048,pool);
    if !pool.stack || pool.slots.len()!=3 || pool.bytes!=2048 { return 192; }
    if pool.slots[0].offset!=pool.slots[2].offset || pool.slots[1].offset==pool.slots[0].offset { return 193; }
    var left = crate.puro_columns.Column.new(1,2);
    var right = crate.puro_columns.Column.new(1,2);
    left.writes.push(crate.puro_columns.Access.new(9,3,2));
    right.writes.push(crate.puro_columns.Access.new(9,3,1));
    if crate.puro_columns.same(left,right) { return 194; }
    return 0;
}

// These target-independent probes do not bind a native stream owner.
mod native_tools {
    pub fn darwin(): bool { return false; }
}
