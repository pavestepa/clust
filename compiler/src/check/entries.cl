// Initial signatures precede the consuming and result-contract feedback
// loop. Keep the queue in declaration order and templates in name order.
use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.loader.{site,contains};
use crate.diagnostic.Diagnostic;
use crate.expressions.copy_name;
use crate.value_types.ValueType;
use crate.nominals.Registry;
use crate.constants.{Values,evaluate,order};
use crate.signatures.generic_count;

// Source contracts grow by union, including assignments to var bindings.
pub class Sources {
    pub ids: Array<usize>;
    new() {
        let ids: Array<usize> = [];
        self.ids = ids;
    }

    pub fn add(var self, id: usize) {
        var i: usize = 0;
        while i<self.ids.len() {
            if self.ids[i]==id { return; }
            i += 1;
        }
        self.ids.push(id);
    }

    pub fn include(var self, other: Sources) {
        var i: usize = 0;
        while i<other.ids.len() { self.add(other.ids[i]); i += 1; }
    }

    pub fn duplicate(self): Sources {
        var result = Sources.new();
        result.ids = self.ids.copy();
        return result;
    }

    pub fn same(self, other: Sources): bool {
        if self.ids.len()!=other.ids.len() { return false; }
        var i: usize = 0;
        while i<self.ids.len() {
            if self.ids[i]!=other.ids[i] { return false; }
            i += 1;
        }
        return true;
    }
}

pub class Entry {
    pub name: String;
    pub id: usize;
    pub declaration: usize;
    pub template: bool;
    // One ordered set of callable targets per argument of a specialized entry.
    pub targets: Array<Sources>;
    pub layouts: Array<usize>;
    pub modes: Array<u8>;
    pub types: Array<ValueType>;
    new(name: String, id: usize, declaration: usize, template: bool) {
        self.name = name;
        self.id = id;
        self.declaration = declaration;
        self.template = template;
        let modes: Array<u8> = [];
        let types: Array<ValueType> = [];
        let targets: Array<Sources> = [];
        self.targets = targets;
        let layouts: Array<usize> = [];
        self.layouts = layouts;
        self.modes = modes;
        self.types = types;
    }
}

pub fn signature(items: Array<ModuleDecl>, f: SyntaxNode, var table: Registry, var entry: Entry, var errors: Array<Diagnostic>) {
    var i: usize = 0;
    while i < f.children.len() && f.children[i].kind==27 {
        if f.children[i].children.len()!=2 {
            errors.push(Diagnostic.new("E0300",String.new("unexpected receiver"),site(f.children[i].span)));
            return;
        }
        let ty = table.resolve(items,f.children[i].children[1],0,errors);
        if errors.len()!=0 { return; }
        let flags = f.children[i].flags;
        let mode: u8 = if (flags & 1)!=0 { 2 } else if (flags & 2)!=0 || !ty.copyable { 1 } else { 0 };
        entry.modes.push(mode);
        entry.types.push(ty);
        i += 1;
    }
    entry.modes.push(3);
    entry.types.push(table.resolve(items,f.children[i],0,errors));
}

pub fn collect(items: Array<ModuleDecl>, var table: Registry, var entries: Array<Entry>, var errors: Array<Diagnostic>) {
    evaluate(items,table.constants,errors);
    table.collect(items,errors);
    if errors.len()!=0 { return; }
    var templates: Array<usize> = [];
    var names: Array<String> = [];
    var i: usize = 0;
    while i < items.len() {
        if items[i].node_tag==12 {
            let duplicate = contains(names,items[i].name);
            if contains(table.constants.names,items[i].name) {
                errors.push(Diagnostic.new("E0301",String.new("function conflicts with a constant declaration"),site(items[i].nodes[0].span)));
            } else if generic_count(items[i].nodes[0].children)>0 {
                if items[i].name.equals(String.new("main")) {
                    errors.push(Diagnostic.new("E0303",String.new("main cannot have generic parameters"),site(items[i].span)));
                }
                if duplicate {
                    errors.push(Diagnostic.new("E0301",String.new("duplicate function declaration"),site(items[i].span)));
                }
                names.push(copy_name(items[i].name));
                order(items,templates,i);
            } else {
                var entry = Entry.new(copy_name(items[i].name),entries.len(),i,false);
                var failures: Array<Diagnostic> = [];
                signature(items,items[i].nodes[0],table,entry,failures);
                if failures.len()>0 {
                    errors.push(Diagnostic.new(failures[0].code,copy_name(failures[0].message),site(failures[0].span)));
                } else {
                    if duplicate { errors.push(Diagnostic.new("E0301",String.new("duplicate function declaration"),site(items[i].nodes[0].span))); }
                    names.push(copy_name(items[i].name));
                    entries.push(entry);
                }
            }
        }
        i += 1;
    }
    i = 0;
    while i < templates.len() {
        entries.push(Entry.new(copy_name(items[templates[i]].name),i,templates[i],true));
        i += 1;
    }
}
