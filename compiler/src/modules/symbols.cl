use core.string.String;
use crate.loader.{Package, Unit, site, prefix, before};
use crate.modules.ModuleDecl;
use crate.diagnostic.{Diagnostic, append_number};
use crate.source.Span;
use crate.expressions.copy_name;
use crate.visibility.restriction;
use crate.bundle.intrinsics;

// A one-based unit index identifies a scope. Zero means no module or no
// restriction. Interned name zero is empty, including for module-only symbols.
pub const DECLARED: u8 = 0;
pub const EXPLICIT: u8 = 1;
pub const GLOB: u8 = 2;
pub const AMBIGUOUS: u8 = 3;

[Copy] pub struct Symbol {
    pub owner: usize;
    pub key: usize;
    pub canonical: usize;
    pub target: usize;
    pub limit: usize;
    pub origin: u8;
    new(owner: usize, key: usize, canonical: usize, target: usize, limit: usize, origin: u8) {
        self.owner = owner;
        self.key = key;
        self.canonical = canonical;
        self.target = target;
        self.limit = limit;
        self.origin = origin;
    }
}

pub fn missing(): Symbol { return Symbol.new(0,0,0,0,0,0); }

fn parent_id(package: Package, unit: Unit): usize {
    if unit.path.len() == 0 { return 0; }
    var i: usize = 0;
    while i < package.units.len() {
        let n = package.units[i].path.len();
        if n + 1 == unit.path.len() && prefix(package.units[i].path, unit.path, n) { return i+1; }
        i += 1;
    }
    assert(false);
    return 0;
}

fn canonical(unit: Unit, rank: usize, name: String): String {
    if rank == 0 && name.equals(String.new("main")) { return String.new("main"); }
    if unit.builtin.equals(String.new("task")) && (name.equals(String.new("timeout")) ||
       name.equals(String.new("deadline")) || name.equals(String.new("select"))) {
        var wait = String.new("$core_task_wait_");
        wait.append_string(name);
        return wait;
    }
    if unit.builtin.equals(String.new("sync")) && name.equals(String.new("exchange")) { return String.new("$core_sync_exchange"); }
    if unit.builtin.equals(String.new("bytes")) {
        var result = String.new("$core_bytes_");
        result.append_string(name);
        return result;
    }
    // Only the embedded libc binding has the audited fresh stream result.
    // The part after the separator remains the original C link symbol.
    if unit.builtin.equals(String.new("fs")) && name.equals(String.new("fopen")) { return String.new("$core_fs::fopen"); }
    if unit.builtin.equals(String.new("intrinsic")) && name.equals(String.new("RawStorage")) { return String.new("$core_raw_storage"); }
    if unit.builtin.equals(String.new("net")) && name.equals(String.new("TcpSocket")) { return String.new("$core_socket"); }
    if unit.builtin.equals(String.new("fs")) && name.equals(String.new("File")) { return String.new("$core_file"); }
    if unit.builtin.equals(String.new("weak")) && name.equals(String.new("Weak")) { return String.new("$core_weak"); }
    if unit.builtin.equals(String.new("string")) && name.equals(String.new("String")) { return String.new("$core_string"); }
    if unit.builtin.equals(String.new("vec")) && name.equals(String.new("Vec")) { return String.new("$core_vec"); }
    var result = String.new("m");
    append_number(result, rank);
    result.append("::");
    result.append_string(name);
    return result;
}

pub class Table {
    pub names: Array<String>;
    pub entries: Array<Symbol>;
    pub parents: Array<usize>;
    pub root: usize;
    pub core: usize;
    new() {
        var names: Array<String> = [];
        names.push(String.new(""));
        let entries: Array<Symbol> = [];
        let parents: Array<usize> = [0];
        self.names = names;
        self.entries = entries;
        self.parents = parents;
        self.root = 0;
        self.core = 0;
    }

    pub fn intern(var self, name: String): usize {
        var i: usize = 0;
        while i < self.names.len() {
            if self.names[i].equals(name) { return i; }
            i += 1;
        }
        self.names.push(copy_name(name));
        return i;
    }

    pub fn lookup(self, owner: usize, name: String): usize {
        var i: usize = 0;
        while i < self.entries.len() {
            if self.entries[i].owner == owner && self.names[self.entries[i].key].equals(name) { return i; }
            i += 1;
        }
        return i;
    }

    pub fn visible(self, limit: usize, owner: usize): bool {
        var id = owner;
        while id != 0 && id != limit { id = self.parents[id]; }
        return id == limit;
    }

    pub fn scope(self, unit: Unit, id: usize, item: ModuleDecl): usize {
        if item.hidden { return id; }
        if item.scope.len() == 0 { return 0; }
        var errors: Array<Diagnostic> = [];
        let depth = restriction(item, unit.path, errors);
        assert(errors.len() == 0);
        var scope = id;
        var i = unit.path.len();
        while i > depth { scope = self.parents[scope]; i -= 1; }
        return scope;
    }

    fn declare(var self, unit: Unit, id: usize, rank: usize, item: ModuleDecl, name: String, span: Span, var errors: Array<Diagnostic>) {
        if self.lookup(id, name) < self.entries.len() {
            errors.push(Diagnostic.new("E0301", String.new("duplicate module declaration"), site(span)));
            return;
        }
        let limit = self.scope(unit, id, item);
        let key = self.intern(name);
        let value = self.intern(canonical(unit, rank, name));
        self.entries.push(Symbol.new(id, key, value, 0, limit, DECLARED));
    }

    pub fn collect(var self, package: Package, var errors: Array<Diagnostic>) {
        self.root = package.order[0]+1;
        var i: usize = 0;
        while i < package.units.len() {
            self.parents.push(parent_id(package, package.units[i]));
            if package.units[i].path.len() == 1 && package.units[i].path[0].equals(String.new("core")) { self.core = i+1; }
            i += 1;
        }
        i = 0;
        while i < package.units.len() {
            let parent = self.parents[i+1];
            if parent != 0 {
                let depth = package.units[i].path.len();
                let key = self.intern(package.units[i].path[depth-1]);
                var limit: usize = 0;
                var j: usize = 0;
                while j < package.units[parent-1].items.len() {
                    if package.units[parent-1].items[j].node_tag == 0 && package.units[parent-1].items[j].name.equals(package.units[i].path[depth-1]) {
                        limit = self.scope(package.units[parent-1], parent, package.units[parent-1].items[j]);
                        break;
                    }
                    j += 1;
                }
                // Synthetic core is reachable by its special root rule only.
                if i+1 != self.core || j < package.units[parent-1].items.len() {
                    self.entries.push(Symbol.new(parent,key,0,i+1,limit,DECLARED));
                }
            }
            i += 1;
        }
        i = 0;
        while i < package.order.len() && errors.len() == 0 {
            self.declarations(package.units[package.order[i]], package.order[i]+1, i, errors);
            i += 1;
        }
    }

    fn declarations(var self, unit: Unit, id: usize, rank: usize, var errors: Array<Diagnostic>) {
        if unit.builtin.equals(String.new("intrinsic")) || unit.builtin.equals(String.new("fs")) || unit.builtin.equals(String.new("net")) {
            let names = intrinsics();
            var j: usize = 0;
            while j < names.len() {
                let key = self.intern(names[j]);
                var intrinsic = String.new("$intrinsic.");
                intrinsic.append_string(names[j]);
                let value = self.intern(intrinsic);
                self.entries.push(Symbol.new(id,key,value,0,id,DECLARED));
                j += 1;
            }
        }
        var i: usize = 0;
        while i < unit.items.len() && errors.len() == 0 {
            if unit.items[i].node_tag >= 16 {
                var j: usize = 0;
                while j < unit.items[i].nodes.len() && errors.len() == 0 {
                    let span = if unit.items[i].node_tag == 17 { site(unit.items[i].nodes[j].span) } else { site(unit.items[i].span) };
                    self.declare(unit, id, rank, unit.items[i], unit.items[i].nodes[j].names[0], span, errors);
                    j += 1;
                }
            } else if unit.items[i].node_tag != 0 {
                self.declare(unit, id, rank, unit.items[i], unit.items[i].name, unit.items[i].span, errors);
            }
            i += 1;
        }
    }

    pub fn exports(self, target: usize, current: usize): Array<Symbol> {
        var result: Array<Symbol> = [];
        var i: usize = 0;
        while i < self.entries.len() {
            let entry = self.entries[i];
            if entry.owner == target && self.visible(entry.limit, current) {
                var at = result.len();
                result.push(duplicate(entry));
                while at > 0 && before(self.names[entry.key], self.names[result[at-1].key]) {
                    let previous = duplicate(result[at-1]);
                    result.set(at, previous);
                    at -= 1;
                }
                result.set(at, duplicate(entry));
            }
            i += 1;
        }
        return result;
    }
}

pub fn duplicate(value: Symbol): Symbol {
    return Symbol.new(value.owner,value.key,value.canonical,value.target,value.limit,value.origin);
}
