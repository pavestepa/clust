// Test-only byte projections of provisional MIR and analysis facts.
use core.string.String;
use crate.transport.{record,number,byte};
use crate.flow.{Builder,Block};
use crate.hir.Node;
use crate.source.Span;
use crate.nominals.Registry;

fn text(value: String) {
    number(value.len());
    var i: usize = 0;
    while i<value.len() { byte(value.at(i)); i += 1; }
}

fn location(span: Span) {
    number(span.source);
    number(span.start);
    number(span.end);
}

fn width(arg: Node): usize {
    if arg.kind==1 { return 9; }
    if arg.kind==2 { return 17+9*arg.children.len(); }
    return 26+arg.name.len();
}

fn write_arg(arg: Node) {
    byte(arg.kind);
    if arg.kind==1 { number(arg.slot); }
    else if arg.kind==2 {
        number(arg.slot);
        number(arg.children.len());
        var i: usize = 0;
        while i<arg.children.len() {
            byte(arg.children[i].kind);
            number(arg.children[i].slot);
            i += 1;
        }
    } else {
        assert(arg.kind==3);
        byte(if arg.ty.equals(String.new("()")) {0} else if arg.ty.equals(String.new("bool")) {1}
            else if arg.ty.equals(String.new("str")) {3} else if arg.ty.equals(String.new("char")) {4}
            else if arg.ty.equals(String.new("f32")) {6} else if arg.ty.equals(String.new("f64")) {7}
            else if arg.ty.len()>2 && arg.ty.at(0)==102 && arg.ty.at(1)==110 {5} else {2});
        number((arg.bits & 18446744073709551615) as usize);
        number((arg.bits >> 64) as usize);
        text(arg.name);
    }
}

fn write_block(block: Block) {
    var length: usize = 41+8*block.ends.len();
    if block.target.kind!=0 { length += width(block.target); }
    if block.kind==7 { length += 17+block.name.len(); }
    var i: usize = 0;
    while i<block.args.len() { length += width(block.args[i]); i += 1; }
    record(43,length);
    location(block.span);
    byte(block.kind);
    number(block.next);
    number(block.other);
    i = 0;
    while i<block.ends.len() { number(block.ends[i]); i += 1; }
    if block.target.kind!=0 { write_arg(block.target); }
    if block.kind==7 {
        byte(block.op);
        number(block.slot);
        text(block.name);
    }
    i = 0;
    while i<block.args.len() {
        write_arg(block.args[i]);
        i += 1;
    }
}

fn emit(f: Node, body: Builder) {
    record(40,32+f.name.len()+f.ty.len()+8*body.parameters.len());
    text(f.name);
    text(f.ty);
    number(0);
    number(body.parameters.len());
    var i: usize = 0;
    while i<body.parameters.len() { number(body.parameters[i]); i += 1; }
    i = 0;
    while i<body.parents.len() {
        record(41,9);
        byte(if body.construction[i] {1} else {0});
        number(body.parents[i]);
        i += 1;
    }
    i = 0;
    while i<body.locals.len() {
        let local = body.locals[i];
        record(42,57+local.name.len()+local.ty.len());
        byte(local.flags);
        location(local.span);
        number(body.owners[i]);
        number(body.fields[i]);
        text(local.name);
        text(local.ty);
        i += 1;
    }
    i = 0;
    while i<body.blocks.len() { write_block(body.blocks[i]); i += 1; }
}

pub fn program(functions: Array<Node>, types: Registry, items: Array<crate.modules.ModuleDecl>, phase: u8,
               remaining: usize, first: Span, var diagnostics: Array<crate.diagnostic.Diagnostic>) {
    let prune = phase!=77;
    let liveness = phase==86;
    let initialization = phase==73;
    var graphs: Array<Builder> = [];
    var edges = crate.calls.Edges.new();
    var direct: Array<bool> = [];
    var i: usize = 0;
    while i<functions.len() {
        var body = Builder.new();
        body.lower(functions[i],types);
        if !crate.structure.validate(body,i,functions,types,items,diagnostics) { return; }
        if prune {
            crate.reachability.prune(body,types,items);
            if initialization {
                var errors: Array<Node> = [];
                crate.initialize.check(body,types,items,errors);
                record(40,8+functions[i].name.len());
                text(functions[i].name);
                var e: usize = 0;
                while e<errors.len() {
                    record(46,8+width(errors[e]));
                    number(errors[e].parameter);
                    write_arg(errors[e]);
                    e += 1;
                }
                i += 1;
                continue;
            }
            if liveness {
                write_liveness(functions[i],body,types,items);
                i += 1;
                continue;
            }
            direct.push(crate.flow.dependencies(body,functions[i].flags!=0,edges));
        }
        if phase==79 || phase==83 || phase==87 || phase==88 || phase==70 { graphs.push(body); }
        else { emit(functions[i],body); }
        i += 1;
    }
    if phase==79 || phase==83 || phase==87 || phase==88 || phase==70 {
        write_results(functions,graphs,edges,types,items,direct,phase,remaining,first,diagnostics);
        return;
    }
    if prune && !liveness && !initialization {
        let callers = edges.reverse();
        callers.propagate(direct);
        i = 0;
        while i<functions.len() {
            record(44,1+8*(edges.starts[i+1]-edges.starts[i]));
            byte(if direct[i] {1} else {0});
            var j = edges.starts[i];
            while j<edges.starts[i+1] { number(edges.targets[j]); j += 1; }
            i += 1;
        }
    }
}

fn write_liveness(f: Node, body: Builder, types: Registry, items: Array<crate.modules.ModuleDecl>) {
    let drops = crate.cleanup_loans.observations(body,types,items);
    var live = crate.live.Liveness.new();
    live.analyze(body,drops);
    record(40,8+f.name.len());
    text(f.name);
    var i: usize = 0;
    while i<body.blocks.len() {
        let eval = body.blocks[i].kind==7;
        let rows: usize = if eval {3} else {2};
        record(45,8*rows*live.words);
        var j: usize = 0;
        while j<live.words {
            number(live.incoming[i*live.words+j] as usize);
            number(live.outgoing[i*live.words+j] as usize);
            if eval { number(live.retained(body.blocks[i],j) as usize); }
            j += 1;
        }
        i += 1;
    }
}

fn write_results(functions: Array<Node>, graphs: Array<Builder>, edges: crate.calls.Edges, types: Registry,
                 items: Array<crate.modules.ModuleDecl>, var effects: Array<bool>, phase: u8,
                 remaining: usize, first: Span, var diagnostics: Array<crate.diagnostic.Diagnostic>) {
    let storage = phase!=79;
    let writing = phase==87 || phase==88 || phase==70;
    var facts: Array<crate.returns.Fact> = [];
    var errors: Array<crate.returns.Failure> = [];
    crate.returns.infer(graphs,edges,types,facts,errors);
    if storage && errors.len()==0 { crate.returns.check_storage(graphs,facts,errors); }
    if writing && errors.len()==0 {
        var writes: Array<crate.returns.Fact> = [];
        let limit: usize = if phase==70 {remaining} else {64};
        crate.returns.infer_writes(graphs,types,facts,writes,errors,phase!=87,limit);
        if phase==70 && errors.len()==0 {
            var evidence = crate.suspension.Evidence.new();
            crate.validation.check(functions,graphs,facts,writes,types,items,edges,effects,evidence,diagnostics);
            if diagnostics.len()!=0 { return; }
        }
        facts = writes;
    }
    if errors.len()!=0 {
        let issue = errors[0];
        if phase==70 {
            diagnostics.push(crate.returns.diagnostic(functions,graphs,issue,first));
            return;
        }
        let body = graphs[issue.function];
        let note = issue.local<body.locals.len();
        let size: usize = if note {24} else {0};
        record(if issue.write {51} else {48},16+issue.message.len()+size);
        number(issue.function);
        text(issue.message);
        if note { location(body.locals[issue.local].span); }
        return;
    }
    var i: usize = 0;
    while i<facts.len() {
        record(40,8+functions[i].name.len());
        text(functions[i].name);
        var length: usize = 1;
        var j: usize = 0;
        if storage {
            while facts[i].origins.len()==0 && j<facts[i].components.len() {
                let part = facts[i].components[j];
                record(if writing {50} else {49},width(part.slot)+width(part.source));
                write_arg(part.slot);
                write_arg(part.source);
                j += 1;
            }
            i += 1;
            continue;
        }
        while j<facts[i].origins.len() {
            length += width(facts[i].origins[j]);
            j += 1;
        }
        record(47,length);
        byte(if length==1 {0} else if facts[i].readonly {1} else {2});
        j = 0;
        while j<facts[i].origins.len() { write_arg(facts[i].origins[j]); j += 1; }
        i += 1;
    }
}
