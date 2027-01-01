// The first pass numbers ordinary declarations before any instantiated
// body. Insert a concrete signature before visiting its body so a recursive
// call can reuse the pending job.
use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.source.Span;
use crate.diagnostic.{Diagnostic,DiagnosticNote,append_number};
use crate.expressions.{copy_name,copy_node};
use crate.loader.{site,contains};
use crate.captures.named;
use crate.constants.number_node;
use crate.signatures.{Bindings,generic_count,is_type};
use crate.nominals.Registry;
use crate.entries.{Entry,Sources,signature};
use crate.value_types.ValueType;
use crate.hir.same;

pub class Job {
    pub key: String;
    pub entry: Entry;
    pub body: SyntaxNode;
    new(key: String, entry: Entry, body: SyntaxNode) {
        self.key = key;
        self.entry = entry;
        self.body = body;
    }
}

pub fn duplicate(entry: Entry): Entry {
    var result = Entry.new(copy_name(entry.name),entry.id,entry.declaration,entry.template);
    var i: usize = 0;
    while i<entry.layouts.len() { result.layouts.push(entry.layouts[i]); i += 1; }
    i = 0;
    while i<entry.targets.len() { result.targets.push(entry.targets[i].duplicate()); i += 1; }
    i = 0;
    while i < entry.types.len() {
        result.types.push(entry.types[i].duplicate());
        result.modes.push(entry.modes[i]);
        i += 1;
    }
    return result;
}

fn key_of(source: SyntaxNode): String {
    if source.kind==2 && source.children.len()==0 { return String.new("()"); }
    return crate.poly_types.name_of(source);
}

fn unresolved(template: SyntaxNode, ty: SyntaxNode, args: Array<SyntaxNode>): bool {
    var i: usize = 0;
    if (ty.kind==1 || ty.kind==11) && ty.names.len()==1 {
        while i<args.len() {
            if args[i].kind==0 && template.children[i].names[0].equals(ty.names[0]) { return true; }
            i += 1;
        }
    }
    i = 0;
    while i<ty.children.len() {
        if unresolved(template,ty.children[i],args) { return true; }
        i += 1;
    }
    return false;
}

pub class Arguments {
    pub args: Array<SyntaxNode>;
    new() {
        let args: Array<SyntaxNode> = [];
        self.args = args;
    }

    pub fn prepare(var self, template: SyntaxNode, supplied: Array<SyntaxNode>, span: Span,
                   items: Array<ModuleDecl>, var table: Registry, var errors: Array<Diagnostic>) {
        let count = generic_count(template.children);
        if supplied.len()>count {
            errors.push(Diagnostic.new("E0370",String.new("too many generic arguments"),site(span)));
            return;
        }
        var names: Array<String> = [];
        var i: usize = 0;
        while i < count {
            if contains(names,template.children[i].names[0]) {
                errors.push(Diagnostic.new("E0301",String.new("duplicate generic parameter"),site(template.children[i].span)));
                return;
            }
            names.push(copy_name(template.children[i].names[0]));
            self.args.push(SyntaxNode.new(0,site(span)));
            i += 1;
        }
        i = 0;
        while i < supplied.len() && errors.len()==0 {
            let constant = template.children[i].kind==5;
            if constant && (!is_type(supplied[i].kind) ||
                (supplied[i].kind==1 && supplied[i].names.len()==1 && supplied[i].children.len()==0)) {
                let source = if supplied[i].kind==1 { named(11,supplied[i].names[0],span) } else { copy_node(supplied[i]) };
                let value = table.constants.eval(source,11,errors);
                if value.error==0 { self.args.set(i,number_node(value,source.span)); }
            } else if !constant && is_type(supplied[i].kind) {
                let value = table.resolve(items,supplied[i],0,errors);
                self.args.set(i,copy_node(supplied[i]));
            } else { errors.push(Diagnostic.new("E0370",String.new("generic argument kind mismatch"),site(span))); }
            i += 1;
        }
    }

    fn index(self, template: SyntaxNode, ty: SyntaxNode): usize {
        if ty.kind==1 && ty.names.len()==1 && ty.children.len()==0 {
            var i: usize = 0;
            while i < self.args.len() {
                if template.children[i].kind==4 && template.children[i].names[0].equals(ty.names[0]) { return i; }
                i += 1;
            }
        }
        return self.args.len();
    }

    pub fn infer(var self, template: SyntaxNode, ty: SyntaxNode, actual: String, types: Registry, span: Span, var errors: Array<Diagnostic>) {
        if actual.len()==0 || errors.len()!=0 { return; }
        let index = self.index(template,ty);
        if index==self.args.len() {
            if ty.kind==1 && ty.children.len()>0 {
                if ty.names[0].equals(String.new("Task")) && ty.children.len()==1 {
                    let task = types.task_index(actual);
                    if task<types.tasks.len() {
                        self.infer(template,ty.children[0],types.tasks[task],types,span,errors);
                    }
                    return;
                }
                let id = types.find(actual);
                if id < types.instances.len() && ty.children.len()==types.instances[id].arguments.len() {
                    var i: usize = 0;
                    while i<ty.children.len() && errors.len()==0 {
                        let name = key_of(types.instances[id].arguments[i]);
                        if types.instances[id].arguments[i].kind==10 && ty.children[i].names.len()==1 {
                            var j: usize = 0;
                            while j<self.args.len() {
                                if template.children[j].kind==5 && template.children[j].names[0].equals(ty.children[i].names[0]) {
                                    if self.args[j].kind==0 { self.args.set(j,named(10,name,span)); }
                                    else if !name.equals(key_of(self.args[j])) {
                                        errors.push(Diagnostic.new("E0371",String.new("conflicting const generic inference"),site(span)));
                                    }
                                }
                                j += 1;
                            }
                        } else { self.infer(template,ty.children[i],name,types,span,errors); }
                        i += 1;
                    }
                }
            } else if ty.kind==2 || ty.kind==9 {
                let id = types.shape(actual);
                if id<types.products.len() && types.products[id].array==(ty.kind==9) {
                    var i: usize = 0;
                    while i<ty.children.len() && i<types.products[id].fields.len() && errors.len()==0 {
                        self.infer(template,ty.children[i],types.products[id].fields[i].name,types,span,errors);
                        i += 1;
                    }
                    if ty.kind==9 && ty.children[1].kind==11 {
                        i = 0;
                        while i<self.args.len() {
                            if template.children[i].kind==5 && template.children[i].names[0].equals(ty.children[1].names[0]) {
                                var text = String.new("");
                                append_number(text,types.products[id].length);
                                if self.args[i].kind==0 { self.args.set(i,named(10,text,span)); }
                                else if !text.equals(key_of(self.args[i])) {
                                    errors.push(Diagnostic.new("E0371",String.new("conflicting const generic inference"),site(span)));
                                }
                            }
                            i += 1;
                        }
                    }
                }
            }
            return;
        }
        if self.args[index].kind==0 {
            let resolved = if actual.equals(String.new("()")) { SyntaxNode.new(2,site(span)) } else { named(1,actual,span) };
            self.args.set(index,resolved);
        } else { same(key_of(self.args[index]),actual,span,errors); }
    }

    pub fn substitute(self, template: SyntaxNode, ty: SyntaxNode): SyntaxNode {
        var bindings = Bindings.new();
        var i: usize = 0;
        while i<self.args.len() {
            if self.args[i].kind!=0 { bindings.add(template.children[i].names[0],copy_node(self.args[i])); }
            i += 1;
        }
        return bindings.apply(ty,false);
    }

    pub fn hint(self, template: SyntaxNode, ty: SyntaxNode): String {
        let index = self.index(template,ty);
        if index==self.args.len() {
            let resolved = self.substitute(template,ty);
            if unresolved(template,resolved,self.args) { return String.new(""); }
            return key_of(resolved);
        }
        if self.args[index].kind==0 { return String.new(""); }
        return key_of(self.args[index]);
    }
}

// A specialization's numeric ID can move when an earlier body schedules
// another job. Match the declaration and its full input convention instead.
pub class Requirement {
    pub sources: Sources;
    pub access: u8;
    pub layout: usize;
    pub result: String;
    pub modes: Array<u8>;
    pub input: Entry;
    pub layouts: Array<usize>;
    new(input: Entry, layouts: Array<usize>) {
        self.sources = Sources.new();
        self.access = 0;
        self.layout = 0;
        self.result = String.new("");
        let modes: Array<u8> = [];
        self.modes = modes;
        self.input = duplicate(input);
        self.layouts = layouts;
    }

    pub fn matches(self, other: Entry): bool {
        if self.input.declaration!=other.declaration || self.input.types.len()!=other.types.len() { return false; }
        var i: usize = 0;
        while i<other.types.len() {
            if i<self.input.targets.len() && i<other.targets.len() {
                if !self.input.targets[i].same(other.targets[i]) { return false; }
            } else if (i<self.input.targets.len() && self.input.targets[i].ids.len()!=0) ||
                      (i<other.targets.len() && other.targets[i].ids.len()!=0) { return false; }
            if self.input.modes[i]!=other.modes[i] || !self.input.types[i].name.equals(other.types[i].name) { return false; }
            let a = if i<self.input.layouts.len() {self.input.layouts[i]} else {0};
            let b = if i<other.layouts.len() {other.layouts[i]} else {0};
            if a!=b { return false; }
            i += 1;
        }
        return true;
    }
}

pub class Queue {
    pub feedback: bool;
    pub remaining: usize;
    pub requirements: Array<Requirement>;
    pub returned: Array<Requirement>;
    pub outputs: Array<Sources>;
    identities: Array<String>;
    pub signatures: Array<Entry>;
    pub pending_calls: Array<Sources>;
    pub types: Registry;
    pub jobs: Array<Job>;
    pub first: usize;
    pub audits: Array<Job>;
    pub constraints: Array<SyntaxNode>;
    pub auditing: bool;
    pub scheduled: Array<String>;
    pub facts: crate.consume.Facts;
    pub ownership_errors: Array<Diagnostic>;
    pub warnings: Array<Diagnostic>;
    pub callbacks: Array<usize>;
    pub sites: Array<Span>;
    new(types: Registry, first: usize) {
        let scheduled: Array<String> = [];
        self.scheduled = scheduled;
        let constraints: Array<SyntaxNode> = [];
        self.constraints = constraints;
        self.types = types;
        self.first = first;
        self.feedback = false;
        self.remaining = 64;
        let requirements: Array<Requirement> = [];
        self.requirements = requirements;
        let returned: Array<Requirement> = [];
        self.returned = returned;
        let outputs: Array<Sources> = [];
        self.outputs = outputs;
        let identities: Array<String> = [];
        self.identities = identities;
        let signatures: Array<Entry> = [];
        self.signatures = signatures;
        let pending_calls: Array<Sources> = [];
        self.pending_calls = pending_calls;
        let jobs: Array<Job> = [];
        self.jobs = jobs;
        let audits: Array<Job> = [];
        self.audits = audits;
        self.auditing = false;
        self.facts = crate.consume.Facts.new();
        let ownership_errors: Array<Diagnostic> = [];
        self.ownership_errors = ownership_errors;
        let warnings: Array<Diagnostic> = [];
        self.warnings = warnings;
        let callbacks: Array<usize> = [];
        let sites: Array<Span> = [];
        self.callbacks = callbacks;
        self.sites = sites;
    }

    // A speculative job number is only valid until the next rollback.
    // Intern its declaration and substitutions, then resolve the key when
    // the indirect call is checked against the rebuilt queue.
    pub fn identity(var self, id: usize): usize {
        if id<self.first { return id; }
        let key = copy_name(self.jobs[id-self.first].key);
        var i: usize = 0;
        while i<self.identities.len() {
            if self.identities[i].equals(key) { return self.first+i; }
            i += 1;
        }
        self.signatures.push(duplicate(self.jobs[id-self.first].entry));
        self.identities.push(key);
        return self.first+i;
    }

    pub fn resolve_identity(self, id: usize): usize {
        if id<self.first { return id; }
        let key = self.identities[id-self.first];
        var i: usize = 0;
        while i<self.jobs.len() {
            if self.jobs[i].key.equals(key) { break; }
            i += 1;
        }
        return self.first+i;
    }

    pub fn returned_identity(self, identity: usize): bool {
        var i: usize = 0;
        while i<self.returned.len() {
            let ids = self.returned[i].sources.ids;
            var j: usize = 0;
            while j<ids.len() {
                if ids[j]==identity { return true; }
                j += 1;
            }
            i += 1;
        }
        return false;
    }

    pub fn result_index(self, input: Entry): usize {
        var i: usize = 0;
        while i<self.returned.len() {
            if self.returned[i].matches(input) { return i; }
            i += 1;
        }
        return i;
    }

    // A component-bearing return can still be an owned aggregate.
    // Preserve its physical shape independently of whole-result access.
    pub fn apply_result(self, input: Entry, var result: crate.hir.Node) {
        let i = self.result_index(input);
        if i<self.returned.len() {
            result.flags = self.returned[i].access;
            result.layout = self.returned[i].layout;
            if self.returned[i].result.len()!=0 { result.ty = copy_name(self.returned[i].result); }
        }
    }

    pub fn demand(self, input: Entry): usize {
        var i: usize = 0;
        while i<self.requirements.len() {
            if self.requirements[i].matches(input) { return i; }
            i += 1;
        }
        return i;
    }

    pub fn learn(var self, input: Entry, body: crate.hir.Node): bool {
        var layouts: Array<usize> = [];
        var modes: Array<u8> = [];
        var changed = false;
        var i: usize = 0;
        while i+1<body.children.len() && layouts.len()<body.slot {
            let local = body.children[i];
            if local.slot!=0 {
                let index = layouts.len();
                let previous = if index<input.layouts.len() {input.layouts[index]} else {0};
                let mode = local.flags & 3;
                if (local.layout!=0 && previous!=local.layout) || mode!=input.modes[index] { changed = true; }
                modes.push(mode);
                layouts.push(local.layout);
            }
            i += 1;
        }
        let id = self.demand(input);
        if !changed && id==self.requirements.len() { return false; }
        if id<self.requirements.len() {
            var updated = false;
            i = 0;
            while i<layouts.len() {
                if self.requirements[id].layouts[i]!=layouts[i] || self.requirements[id].modes[i]!=modes[i] {
                    updated = true;
                }
                i += 1;
            }
            if !updated { return false; }
        }
        var requirement = Requirement.new(input,layouts);
        requirement.modes = modes;
        if id==self.requirements.len() { self.requirements.push(requirement); }
        else { self.requirements.set(id,requirement); }
        return true;
    }

    // A synchronous function used with linked inputs needs its own
    // resumable entry. Keep the ordinary calling convention at direct calls.
    pub fn task_entry(var self, base: Entry, linked: bool, items: Array<ModuleDecl>): Entry {
        var needs = false;
        var i: usize = 0;
        while i+1<base.types.len() {
            if base.modes[i]!=0 { needs = true; }
            i += 1;
        }
        if !needs || (linked && (items[base.declaration].nodes[0].flags & 1)!=0) { return duplicate(base); }
        var key = String.new(if linked {"$linked$"} else {"$owned$"});
        append_number(key,base.id);
        i = 0;
        while i<self.jobs.len() {
            if self.jobs[i].key.equals(key) { return duplicate(self.jobs[i].entry); }
            i += 1;
        }
        var source = if base.id<self.first {copy_node(items[base.declaration].nodes[0])}
            else {copy_node(self.jobs[base.id-self.first].body)};
        var entry = duplicate(base);
        entry.id = self.first+self.jobs.len();
        entry.name.append("$entry");
        append_number(entry.name,entry.id);
        if linked {
            source.flags = source.flags | 1;
        } else {
            i = 0;
            while i+1<entry.types.len() { entry.modes[i] = 0; i += 1; }
        }
        self.jobs.push(Job.new(key,duplicate(entry),source));
        return entry;
    }

    // Callable types alone do not identify their targets. Keep entry
    // specializations separate from template instantiations and spawn jobs.
    pub fn call_entry(var self, base: Entry, targets: Array<Sources>, arguments: Array<crate.hir.Node>,
                      items: Array<ModuleDecl>, var errors: Array<Diagnostic>): Entry {
        var key = String.new("$signature$");
        append_number(key,base.id);
        var i: usize = 0;
        while i<targets.len() {
            key.append("$");
            var j: usize = 0;
            while j<targets[i].ids.len() {
                if j!=0 { key.append(","); }
                append_number(key,targets[i].ids[j]);
                j += 1;
            }
            key.append("@");
            append_number(key,arguments[i].layout);
            // The same layout can have an owning entry and a retained input.
            key.append("/");
            append_number(key,base.modes[i] as usize);
            if !base.types[i].name.equals(arguments[i].ty) {
                key.append(":");
                append_number(key,arguments[i].ty.len());
                key.append(":");
                key.append_string(arguments[i].ty);
            }
            i += 1;
        }
        i = 0;
        while i<self.jobs.len() {
            if self.jobs[i].key.equals(key) { return duplicate(self.jobs[i].entry); }
            i += 1;
        }
        let source = if base.id<self.first {copy_node(items[base.declaration].nodes[0])}
            else {copy_node(self.jobs[base.id-self.first].body)};
        var entry = duplicate(base);
        entry.id = self.first+self.jobs.len();
        entry.name.append("$entry");
        append_number(entry.name,entry.id);
        i = 0;
        entry.layouts.clear();
        while i<arguments.len() {
            entry.layouts.push(arguments[i].layout);
            let actual = arguments[i].ty;
            let expected = base.types[i].name;
            let subtype = base.modes[i]!=0 && crate.hir.root(arguments[i])!=18446744073709551615 && self.types.subtype(expected,actual);
            if subtype || (!actual.equals(expected) && crate.modes.compatible(expected,actual,self.types)) {
                entry.types[i] = self.types.canonical(actual,arguments[i].span,errors);
            }
            i += 1;
        }
        entry.targets = targets;
        self.jobs.push(Job.new(key,duplicate(entry),source));
        return entry;
    }

    // Validate synthetic defaults with independent type markers. Const
    // arguments use the same representative value as the Rust checker.
    pub fn defaults(var self, items: Array<ModuleDecl>, entries: Array<Entry>, var errors: Array<Diagnostic>) {
        let prefix = String.new("$default$");
        var i = self.first;
        while i<entries.len() && errors.len()==0 {
            let input = entries[i];
            var j: usize = 0;
            while j<prefix.len() && j<input.name.len() && prefix.at(j)==input.name.at(j) { j += 1; }
            if j==prefix.len() {
                let template = items[input.declaration].nodes[0];
                var actual = Bindings.new();
                j = 0;
                while j<generic_count(template.children) {
                    let parameter = template.children[j];
                    if parameter.kind==5 { actual.add(parameter.names[0],named(10,String.new("2"),parameter.span)); }
                    j += 1;
                }
                self.audit(items,input,template,actual,input.name,errors);
            }
            i += 1;
        }
    }

    fn audit(var self, items: Array<ModuleDecl>, base: Entry, template: SyntaxNode, actual: Bindings,
             key: String, var errors: Array<Diagnostic>) {
        if self.auditing { return; }
        var i: usize = 0;
        while i < self.audits.len() {
            if self.audits[i].key.equals(key) { return; }
            i += 1;
        }
        var bindings = Bindings.new();
        i = 0;
        while i < generic_count(template.children) {
            let parameter = copy_name(template.children[i].names[0]);
            if template.children[i].kind==5 {
                let variable = named(11,parameter,template.children[i].span);
                bindings.add(parameter,actual.apply(variable,false));
            } else {
                // A concrete integer caller must not make arithmetic legal
                // in an unconstrained body. Use a distinct opaque record.
                var marker = String.new("$audit<generic ");
                marker.append_string(base.name);
                marker.append(":{}:");
                marker.append_string(parameter);
                marker.append(">");
                var implicit = false;
                var explicit = false;
                var plain = false;
                var j: usize = 0;
                let count = template.children[i].children.len() - (template.children[i].flags as usize);
                while j < count {
                    let bound = key_of(template.children[i].children[j]);
                    if bound.equals(String.new("Plain")) { plain = true; explicit = true; implicit = true; }
                    if bound.equals(String.new("Copy")) { explicit = true; implicit = true; }
                    j += 1;
                }
                var bounds = named(1,marker,template.children[i].span);
                j = 0;
                while j<count {
                    bounds.children.push(copy_node(template.children[i].children[j]));
                    j += 1;
                }
                self.constraints.push(bindings.apply(bounds,false));
                bindings.add(parameter,named(1,marker,template.children[i].span));
                var audit = ValueType.new(marker,0,1,implicit,false,explicit);
                audit.plain_marker = plain;
                self.types.markers.push(audit);
            }
            i += 1;
        }
        let body = crate.instantiation.function(template,bindings);
        var entry = Entry.new(copy_name(base.name),0,base.declaration,false);
        signature(items,body,self.types,entry,errors);
        if errors.len()==0 { self.facts.apply(entry); }
        if errors.len()==0 { self.audits.push(Job.new(copy_name(key),entry,body)); }
    }

    // Visit each concrete type once per pass. A recursive field can point
    // back to the same class, so remember the key before descending.
    pub fn schedule(var self, key: String, span: Span, items: Array<ModuleDecl>, entries: Array<Entry>,
                    var errors: Array<Diagnostic>) {
        if self.auditing || errors.len()!=0 || contains(self.scheduled,key) { return; }
        self.scheduled.push(copy_name(key));
        let product = self.types.shape(key);
        if product<self.types.products.len() {
            var field: usize = 0;
            while field<self.types.products[product].fields.len() {
                let child = copy_name(self.types.products[product].fields[field].name);
                self.schedule(child,span,items,entries,errors);
                field += 1;
            }
            return;
        }
        let id = self.types.find(key);
        if id==self.types.instances.len() { return; }
        let owner = self.types.instances[id].declaration;
        let name = crate.environment.qualified(items[owner].name,String.new("$drop"));
        var index = self.first;
        while index<entries.len() && !entries[index].name.equals(name) { index += 1; }
        if index<entries.len() {
            var args = Arguments.new();
            var j: usize = 0;
            while j<self.types.instances[id].arguments.len() {
                args.args.push(copy_node(self.types.instances[id].arguments[j]));
                j += 1;
            }
            let job = self.request(items,entries[index],args,span,errors);
        }
        var i: usize = 0;
        while i<self.types.instances[id].fields.len() {
            let child = copy_name(self.types.instances[id].fields[i].name);
            self.schedule(child,span,items,entries,errors);
            i += 1;
        }
    }

    // A destructor with the declared parameter type cannot assume that
    // every physical field is owned. Reuse an existing entry when the
    // receiver has the same layout as a previously scheduled destructor.
    pub fn schedule_drop(var self, local: crate.hir.Node, items: Array<ModuleDecl>, entries: Array<Entry>,
                         var errors: Array<Diagnostic>) {
        let id = self.types.find(local.ty);
        if id==self.types.instances.len() || !self.types.instances[id].handle { return; }
        let owner = self.types.instances[id].declaration;
        let name = crate.environment.qualified(items[owner].name,String.new("$drop"));
        var index: usize = 0;
        while index<entries.len() && !entries[index].name.equals(name) { index += 1; }
        if index==entries.len() { return; }
        var base = duplicate(entries[index]);
        if base.template {
            var j: usize = 0;
            while j<self.jobs.len() {
                let candidate = self.jobs[j].entry;
                if candidate.declaration==base.declaration && candidate.layouts.len()==0 && candidate.types[0].name.equals(local.ty) {
                    base = duplicate(candidate);
                    break;
                }
                j += 1;
            }
        }
        if base.template { return; }
        let targets: Array<Sources> = [Sources.new()];
        var args: Array<crate.hir.Node> = [];
        args.push(crate.hir.copy_place(local));
        let next = self.call_entry(base,targets,args,items,errors);
    }

    pub fn request(var self, items: Array<ModuleDecl>, base: Entry, inferred: Arguments, span: Span,
                   var errors: Array<Diagnostic>): usize {
        let template = copy_node(items[base.declaration].nodes[0]);
        var bindings = Bindings.new();
        var key = copy_name(base.name);
        var audit_key = copy_name(base.name);
        var types: Array<ValueType> = [];
        var i: usize = 0;
        while i < inferred.args.len() {
            if inferred.args[i].kind==0 && template.children[i].flags==0 {
                errors.push(Diagnostic.new("E0371",String.new("generic arguments cannot be inferred; supply them explicitly"),site(span)));
                return 0;
            }
            let source = if inferred.args[i].kind!=0 { copy_node(inferred.args[i]) }
                else { bindings.apply(template.children[i].children[template.children[i].children.len()-1],false) };
            key.append(":");
            if template.children[i].kind==5 {
                let value = self.types.constants.eval(source,11,errors);
                if value.error!=0 {
                    if errors.len()==0 { errors.push(Diagnostic.new("E0371",String.new("generic arguments cannot be inferred; supply them explicitly"),site(span))); }
                    return 0;
                }
                append_number(key,value.raw as usize);
                audit_key.append(":");
                append_number(audit_key,value.raw as usize);
                bindings.add(template.children[i].names[0],number_node(value,source.span));
            } else {
                let value = self.types.resolve(items,source,0,errors);
                if errors.len()!=0 { return 0; }
                key.append_string(value.name);
                types.push(value);
                bindings.add(template.children[i].names[0],source);
            }
            i += 1;
        }
        var failures: Array<Diagnostic> = [];
        crate.claims.constraints(items,template.children,bindings,types,self.types,self.constraints,failures);
        if failures.len()!=0 {
            var d = Diagnostic.new(failures[0].code,copy_name(failures[0].message),site(span));
            d.notes.push(DiagnosticNote.new(site(failures[0].span),String.new("required by this generic constraint")));
            errors.push(d);
            return 0;
        }
        self.audit(items,base,template,bindings,audit_key,errors);
        if errors.len()!=0 { return 0; }
        var count: usize = 0;
        i = 0;
        while i < self.jobs.len() {
            if self.jobs[i].entry.declaration==base.declaration {
                if self.jobs[i].key.equals(key) { return i; }
                count += 1;
            }
            i += 1;
        }
        if count>=256 {
            errors.push(Diagnostic.new("E0372",String.new("specialization limit exceeded; possible infinitely growing generic recursion"),site(span)));
            return 0;
        }
        let body = crate.instantiation.function(template,bindings);
        let id = self.first+self.jobs.len();
        var name = copy_name(base.name);
        name.append("$g");
        append_number(name,id);
        var entry = Entry.new(name,id,base.declaration,false);
        signature(items,body,self.types,entry,errors);
        if errors.len()==0 { self.facts.apply(entry); }
        if errors.len()!=0 { return 0; }
        self.jobs.push(Job.new(key,entry,body));
        return i;
    }
}
