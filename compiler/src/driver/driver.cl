mod manifest;
mod native_tools;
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
mod contract_text;
mod suspension;
mod linked_tasks;
mod decimal;
mod construction_state;
mod calls;
mod validation;
mod provenance;
mod cleanup_loans;
mod structure;
mod exits;
mod live;
mod initialize;
mod returns;
mod flow;
mod reachability;
mod claims;
mod hir;
mod bodies;
mod shared_calls;
mod io_calls;
mod atomics;
mod future;
mod modes;
mod specialize;
mod members;
mod patterns;
mod consume;
mod entries;
mod nominals;
mod value_types;
mod layout;
mod type_layout;
mod methods;
mod dispatch;
mod poly_types;
mod polymorphism;
mod bases;
mod base_calls;
mod defaults;
mod instantiation;
mod adapters;
mod interfaces;
mod forwarding;
mod preparation;
mod signatures;
mod constants;
mod integer;
mod hierarchy;
mod construction;
mod closures;
mod environment;
mod captures;
mod profile;
use crate.profile.{parent,mixed};
mod alphabet;
mod aggregates;
mod arrays;
mod attributes;
mod bundle;
mod cells;
mod cursor;
mod diagnostic;
mod disk;
mod expressions;
mod functions;
mod iteration;
mod lexer;
mod linker;
mod loader;
mod modules;
mod rewrite;
mod source;
mod symbols;
mod trusted;
mod types;
mod visibility;
mod puro_trials;
mod puro_models;
mod puro_snapshots;
mod puro_roundtrip;
mod puro_lifetimes;
mod puro_text;
mod puro_digits;
mod puro_slots;
mod puro_packed;
use core.string.String;
use crate.disk.{arg, argc, canonical, read_file};
use crate.diagnostic.Diagnostic;
use crate.loader.{File, Package, bytes};
use crate.source.Source;
use crate.symbols.Table;
use crate.modules.{ModuleDecl, parse_modules};
use crate.linker.link;
use crate.rewrite.rewrite;
use crate.cursor.Cursor;
use crate.lexer.Lexed;

extern "C" fn write(fd: i32, data: Array<u8>): i64;

fn line(fd: i32, message: String) {
    var data = bytes(message);
    data.push(10);
    unsafe* { write(fd,data); }
}

fn report(errors: Array<Diagnostic>, sources: Array<Source>): i32 {
    var i: usize = 0;
    while i < errors.len() {
        line(2,errors[i].render(sources));
        i += 1;
    }
    return 1;
}

fn syntax(path: String, text: Array<u8>): i32 {
    var sources: Array<Source> = [];
    sources.push(Source.new(0,bytes(path),text));
    var scan = Lexed.new(0);
    scan.run(sources[0].text);
    var seen: Array<String> = [];
    var failures: Array<String> = [];
    if mixed(parent(path),scan.tokens,sources[0].text,seen,failures) {
        line(2,String.new("application Rust imports are retired; use extern C and FFI"));
        return 1;
    }
    if failures.len() > 0 { line(2,failures[0]); return 1; }
    if scan.diagnostics.len() > 0 { return report(scan.diagnostics,sources); }
    var c = Cursor.new(scan.tokens);
    var items: Array<ModuleDecl> = [];
    var errors: Array<Diagnostic> = [];
    parse_modules(c,items,errors);
    if errors.len() > 0 { return report(errors,sources); }
    line(1,String.new("syntax passed (not a type or ownership check)"));
    return 0;
}

fn origins(functions: Array<crate.hir.Node>, graphs: Array<crate.flow.Builder>, edges: crate.calls.Edges,
           types: crate.nominals.Registry, writing: bool, sources: Array<Source>,
           items: Array<ModuleDecl>, var effects: Array<bool>, first: crate.source.Span, remaining: usize): i32 {
    var facts: Array<crate.returns.Fact> = [];
    var issues: Array<crate.returns.Failure> = [];
    crate.returns.infer(graphs,edges,types,facts,issues);
    if issues.len()==0 { crate.returns.check_storage(graphs,facts,issues); }
    var writes: Array<crate.returns.Fact> = [];
    if writing && issues.len()==0 { crate.returns.infer_writes(graphs,types,facts,writes,issues,true,remaining); }
    if issues.len()!=0 {
        let error = crate.returns.diagnostic(functions,graphs,issues[0],first);
        line(2,error.render(sources));
        return 1;
    }
    if writing {
        var errors: Array<Diagnostic> = [];
        var evidence = crate.suspension.Evidence.new();
        crate.validation.check(functions,graphs,facts,writes,types,items,edges,effects,evidence,errors);
        if errors.len()!=0 { return report(errors,sources); }
        var count: usize = 0;
        var index: usize = 0;
        while index<writes.len() {
            count += writes[index].components.len();
            index += 1;
        }
        var summary = String.new("provisional storage writes for ");
        crate.diagnostic.append_number(summary,writes.len());
        summary.append(" functions, ");
        crate.diagnostic.append_number(summary,count);
        summary.append(" write dependencies");
        line(1,summary);
        return 0;
    }
    var borrowed: usize = 0;
    var components: usize = 0;
    var i: usize = 0;
    while i<facts.len() {
        if facts[i].origins.len()>0 { borrowed += 1; }
        else { components += facts[i].components.len(); }
        i += 1;
    }
    var message = String.new("provisional result origins for ");
    crate.diagnostic.append_number(message,facts.len());
    message.append(" functions, ");
    crate.diagnostic.append_number(message,borrowed);
    message.append(" borrowed results, ");
    crate.diagnostic.append_number(message,components);
    message.append(" storage dependencies");
    line(1,message);
    return 0;
}

fn resolve_project(path: String, text: Array<u8>, prepare: bool, bodies: bool, flow: bool, loans: bool, writing: bool, checking: bool, emitting: bool, options: crate.native_tools.Options): i32 {
    var files: Array<File> = [];
    files.push(File.new(crate.expressions.copy_name(path),text.copy()));
    var package = Package.new();
    package.load(files);
    if package.errors.len() > 0 { return report(package.errors,package.sources); }
    var table = Table.new();
    var errors: Array<Diagnostic> = [];
    link(table, package, errors);
    var result: Array<ModuleDecl> = [];
    rewrite(table, package, result, errors);
    if errors.len() > 0 { return report(errors,package.sources); }
    if prepare || bodies {
        var lowered: Array<ModuleDecl> = [];
        var symbols: Array<crate.adapters.Symbol> = [];
        crate.preparation.declarations(result,lowered,symbols,errors);
        if errors.len() > 0 { return report(errors,package.sources); }
        if bodies {
            let registry = crate.nominals.Registry.new(crate.constants.Values.new());
            var queue = crate.specialize.Queue.new(registry,0);
            var entries: Array<crate.entries.Entry> = [];
            crate.entries.collect(lowered,queue.types,entries,errors);
            var functions: Array<crate.hir.Node> = [];
            queue.feedback = writing;
            if errors.len()==0 { crate.bodies.check(lowered,entries,queue,functions,errors); }
            if writing && errors.len()==0 { crate.bodies.feedback(lowered,entries,queue,functions,errors); }
            if errors.len()!=0 { return report(errors,package.sources); }
            if writing { crate.suspension.exports(functions,symbols); }
            if checking {
                let first = if result.len()>0 {crate.loader.site(result[0].span)} else {crate.source.Span.new(0,0,0)};
                let mode = crate.native_tools.puro_mode();
                let early = mode!=0 && crate.semantic.stage()>=8;
                let reuse = emitting && early && crate.semantic.stage()==31 && options.checked && mode==2;
                var cache = crate.semantic_cache.Cache.new(reuse,crate.native_tools.explain(),queue.types,lowered,symbols);
                let checked = crate.validation.Checked.new(functions,queue.types,lowered,first,queue.remaining,early,cache,errors);
                if !checked.accepted() { return report(errors,package.sources); }
                if queue.warnings.len()!=0 { report(queue.warnings,package.sources); }
                if mode>2 { line(2,String.new("CLUST_PURO must be off, analyze or optimize")); return 1; }
                if mode!=0 && crate.semantic.stage()<0 { line(2,String.new("CLUST_SEMANTIC must be off, s0 through s6, u0 through u3, v0 through v3, a0 through a8, a8.2, a8.3, a8.4, f0 through f3")); return 1; }
                var output = crate.ir_module.Module.new();
                let runtime_mode = crate.native_tools.runtime_mode();
                if runtime_mode<0 { line(2,String.new("CLUST_RUNTIME must be clust or rust")); return 1; }
                output.native_io = runtime_mode==1;
                output.mode = mode;
                output.explain = emitting && crate.native_tools.explain();
                output.checked = options.checked;
                output.arm64 = crate.native_tools.arm64();
                checked.emit(output,functions,queue.types,lowered,symbols,package.sources);
                if output.mode==2 && output.error.len()!=0 {
                    // Only the native baseline is a valid fallback. Never reuse
                    // declarations, locations or layout hints from the failed plan.
                    var baseline = crate.ir_module.Module.new();
                    baseline.native_io = output.native_io;
                    baseline.arm64 = output.arm64;
                    baseline.checked = output.checked;
                    if output.explanation.len()!=0 {
                        baseline.explanation.append_string(output.explanation);
                        baseline.explanation.append("PURO emission fallback: ");
                        baseline.explanation.append_string(output.error);
                        baseline.explanation.append("\n");
                    }
                    checked.emit(baseline,functions,queue.types,lowered,symbols,package.sources);
                    output = baseline;
                }
                if emitting && output.mode==2 && output.error.len()==0 { cache.publish(output.explanation); }
                if output.explanation.len()!=0 {
                    let plan = bytes(output.explanation);
                    unsafe* { write(2,plan); }
                }
                if output.error.len()!=0 { line(2,output.error); return 1; }
                // Validate target support on the same path as build, without
                // materializing the final text or invoking external tools.
                if !emitting {
                    line(1,String.new("type check passed"));
                    return 0;
                }
                let data = bytes(output.finish());
                if options.build {
                    if options.kind==0 && !output.executable { line(2,String.new("executable requires main")); return 1; }
                    if !options.protect(package.sources) { line(2,String.new("output would overwrite source")); return 1; }
                    let runtime = crate.native_tools.runtime_path(output.native_io);
                    if options.kind==0 && output.runtime && !crate.disk.regular(runtime) {
                        var error = String.new("missing prebuilt continuation runtime at ");
                        error.append_string(runtime);
                        if output.native_io { error.append("; build runtime/clust/build_runtime.py or set CLUST_RUNTIME_LIB"); }
                        else { error.append("; install libclust_runtime.a beside clust or set CLUST_RUNTIME_LIB"); }
                        line(2,error);
                        return 1;
                    }
                    var failure = String.new("");
                    let code = options.produce(data,output,runtime,failure);
                    if failure.len()!=0 { line(2,failure); }
                    if options.run || code!=0 { return code; }
                    var message = String.new("built ");
                    message.append_string(options.message_path());
                    line(1,message);
                    return 0;
                }
                let count = data.len() as i64;
                unsafe* { if write(1,data)!=count { return 1; } }
                return 0;
            }
            if flow {
                var count: usize = 0;
                var i: usize = 0;
                var edges = crate.calls.Edges.new();
                var effects: Array<bool> = [];
                var graphs: Array<crate.flow.Builder> = [];
                while i<functions.len() {
                    var graph = crate.flow.Builder.new();
                    graph.lower(functions[i],queue.types);
                    if !crate.structure.validate(graph,i,functions,queue.types,lowered,errors) { return report(errors,package.sources); }
                    crate.reachability.prune(graph,queue.types,lowered);
                    effects.push(crate.flow.dependencies(graph,functions[i].flags!=0,edges));
                    count += graph.blocks.len();
                    if loans { graphs.push(graph); }
                    i += 1;
                }
                if loans {
                    let first = if result.len()>0 {crate.loader.site(result[0].span)} else {crate.source.Span.new(0,0,0)};
                    return origins(functions,graphs,edges,queue.types,writing,package.sources,lowered,effects,first,queue.remaining);
                }
                let callers = edges.reverse();
                callers.propagate(effects);
                var message = String.new("unverified MIR for ");
                crate.diagnostic.append_number(message,functions.len());
                message.append(" functions and ");
                crate.diagnostic.append_number(message,count);
                message.append(" blocks");
                line(1,message);
                return 0;
            }
            var summary = String.new("provisional HIR for ");
            crate.diagnostic.append_number(summary,functions.len());
            summary.append(" functions (ownership and MIR verification pending)");
            line(1,summary);
            return 0;
        }
        line(1,String.new("experimental syntax preparation completed (not a type or ownership check)"));
        return 0;
    }
    line(1,String.new("module resolution passed (not a type or ownership check)"));
    return 0;
}

pub extern "C" fn clust_frontend(): i32 {
    let command = arg(1);
    let single = command.equals(String.new("syntax"));
    if argc()==1 || (argc()==2 && command.equals(String.new("--help"))) {
        line(1,String.new("Usage: clust-frontend <syntax|check|emit-llvm|build|run> [file.cl|project-directory|Clust.toml] [options]\nOptions: --release --overflow-checks=on|off --package-name=app\nBuild: --emit=object | --emit=staticlib -o <output>\nRun: [-- <program arguments>]"));
        return 0;
    }
    if argc()==2 && command.equals(String.new("--version")) {
        line(1,String.new("clust 0.1.0 (development)"));
        return 0;
    }
    let run = command.equals(String.new("run"));
    let build = run || command.equals(String.new("build"));
    let emitting = build || command.equals(String.new("emit-llvm"));
    let checking = emitting || command.equals(String.new("check"));
    var options = crate.native_tools.Options.new(build);
    options.run = run;
    if checking || single {
        let problem = options.parse();
        if problem.len()!=0 { line(2,problem); return 1; }
    }
    let writing = checking || command.equals(String.new("writes"));
    let loans = writing || command.equals(String.new("origins"));
    let flow = loans || command.equals(String.new("mir"));
    let bodies = flow || command.equals(String.new("hir"));
    let prepare = command.equals(String.new("prepare"));
    if (!single && !checking && argc()!=3) || (!single && !prepare && !bodies && !command.equals(String.new("resolve"))) {
        line(2,String.new("invalid command; use --help"));
        return 1;
    }
    let input = if single || checking {crate.expressions.copy_name(options.project.entry)} else {arg(2)};
    var errors: Array<String> = [];
    let path = if single { crate.expressions.copy_name(input) } else { canonical(input,errors) };
    if errors.len() == 0 {
        let data = read_file(path,errors);
        if errors.len() == 0 {
            if single { return syntax(path,data); }
            if checking {
                var scan = Lexed.new(0);
                scan.run(data);
                var seen: Array<String> = [];
                if mixed(parent(input),scan.tokens,data,seen,errors) {
                    line(2,String.new("application Rust imports are retired; use extern C and FFI"));
                    return 1;
                }
                if errors.len()!=0 { line(2,errors[0]); return 1; }
            }
            return resolve_project(path,data,prepare,bodies,flow,loans,writing,checking,emitting,options);
        }
    }
    var message = String.new("");
    message.append_string(input);
    if single || checking { message.append(": "); }
    else { message.append(":1:1: error[E0500]: "); }
    message.append_string(errors[0]);
    line(2,message);
    return 1;
}
