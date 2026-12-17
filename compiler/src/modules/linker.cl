use core.string.String;
use crate.loader.{Package, Unit, site};
use crate.modules.{ModuleDecl, Binding};
use crate.symbols.{Table, Symbol, duplicate, missing, DECLARED, EXPLICIT, GLOB, AMBIGUOUS};
use crate.source.Span;
use crate.diagnostic.Diagnostic;

// The path may be a prefix of a longer expression or variant pattern.
pub fn resolve(table: Table, current: usize, path: Array<String>, length: usize, span: Span, var errors: Array<Diagnostic>): Symbol {
    var id = current;
    var i: usize = 0;
    if length > 0 {
        if path[0].equals(String.new("crate")) { id = table.root; i = 1; }
        else if path[0].equals(String.new("self")) { i = 1; }
        else if path[0].equals(String.new("super")) {
            while i < length && path[i].equals(String.new("super")) {
                id = table.parents[id];
                if id == 0 {
                    errors.push(Diagnostic.new("E0501", String.new("super escapes the crate root"), site(span)));
                    return missing();
                }
                i += 1;
            }
        } else if table.core != 0 && path[0].equals(String.new("core")) && table.lookup(current, path[0]) == table.entries.len() {
            id = table.core;
            i = 1;
        }
    }
    var result = Symbol.new(current,0,0,id,0,DECLARED);
    while i < length {
        if result.target == 0 {
            errors.push(Diagnostic.new("E0503", String.new("path segment is not a module"), site(span)));
            return missing();
        }
        let index = table.lookup(result.target, path[i]);
        if index == table.entries.len() {
            var message = String.new("unresolved module path '");
            var j: usize = 0;
            while j < length {
                if j > 0 { message.append("."); }
                message.append_string(path[j]);
                j += 1;
            }
            message.append("'");
            errors.push(Diagnostic.new("E0503", message, site(span)));
            return missing();
        }
        result = duplicate(table.entries[index]);
        if result.origin == AMBIGUOUS {
            var message = String.new("ambiguous glob name '");
            message.append_string(path[i]);
            message.append("'");
            errors.push(Diagnostic.new("E0502", message, site(span)));
            return missing();
        }
        if !table.visible(result.limit, current) {
            var message = String.new("'");
            message.append_string(path[i]);
            message.append("' is private");
            errors.push(Diagnostic.new("E0504", message, site(span)));
            return missing();
        }
        i += 1;
    }
    return Symbol.new(result.owner,result.key,result.canonical,result.target,result.limit,result.origin);
}

fn insert(var table: Table, current: usize, item: ModuleDecl, limit: usize, key: usize, symbol: Symbol, glob: bool, var errors: Array<Diagnostic>): bool {
    let index = table.lookup(current, table.names[key]);
    if index < table.entries.len() {
        let old = duplicate(table.entries[index]);
        if old.canonical == symbol.canonical && (symbol.target == 0 || old.target == symbol.target) { return false; }
        if glob {
            if old.origin != GLOB { return false; }
            table.entries.set(index, Symbol.new(current,key,old.canonical,old.target,old.limit,AMBIGUOUS));
            return true;
        }
        if old.origin != GLOB && old.origin != AMBIGUOUS {
            if old.target != 0 && old.canonical == 0 && symbol.target == 0 {
                table.entries.set(index, Symbol.new(current,key,symbol.canonical,old.target,old.limit,old.origin));
                return true;
            }
            errors.push(Diagnostic.new("E0502", String.new("use conflicts with an existing name"), site(item.span)));
            return false;
        }
    }
    if !item.hidden && !table.visible(symbol.limit, limit) {
        errors.push(Diagnostic.new("E0504", String.new("re-export exceeds the declaration's visibility"), site(item.span)));
        return false;
    }
    let origin = if symbol.origin == AMBIGUOUS { AMBIGUOUS } else if glob { GLOB } else { EXPLICIT };
    let next = Symbol.new(current,key,symbol.canonical,symbol.target,limit,origin);
    if index == table.entries.len() { table.entries.push(next); }
    else { table.entries.set(index, next); }
    return true;
}

fn apply_binding(var table: Table, current: usize, item: ModuleDecl, limit: usize, binding: Binding, var errors: Array<Diagnostic>): bool {
    var pending: Array<Diagnostic> = [];
    let symbol = resolve(table, current, binding.path, binding.path.len(), item.span, pending);
    if pending.len() != 0 { return false; }
    if !binding.glob {
        let key = if binding.alias.len() > 0 { table.intern(binding.alias) }
            else { table.intern(binding.path[binding.path.len()-1]) };
        return insert(table,current,item,limit,key,symbol,false,errors);
    }
    if symbol.target == 0 { return false; }
    let exports = table.exports(symbol.target, current);
    var changed = false;
    var i: usize = 0;
    while i < exports.len() && errors.len() == 0 {
        if insert(table,current,item,limit,exports[i].key,exports[i],true,errors) { changed = true; }
        i += 1;
    }
    return changed;
}

pub fn verify_uses(table: Table, unit: Unit, id: usize, var errors: Array<Diagnostic>) {
    var i: usize = 0;
    while i < unit.items.len() {
        var j: usize = 0;
        while j < unit.items[i].bindings.len() {
            let symbol = resolve(table,id,unit.items[i].bindings[j].path,unit.items[i].bindings[j].path.len(),unit.items[i].span,errors);
            if errors.len() > 0 { return; }
            if unit.items[i].bindings[j].glob && symbol.target == 0 {
                errors.push(Diagnostic.new("E0503", String.new("glob use requires a module"), site(unit.items[i].span)));
                return;
            }
            j += 1;
        }
        i += 1;
    }
}

// Re-exports may depend on later modules, including cycles. Defer missing
// paths until no insertion or change of origin is possible.
pub fn link(var table: Table, package: Package, var errors: Array<Diagnostic>) {
    table.collect(package, errors);
    var changed = true;
    while changed && errors.len() == 0 {
        changed = false;
        var rank: usize = 0;
        while rank < package.order.len() {
            let u = package.order[rank];
            var i: usize = 0;
            while i < package.units[u].items.len() {
                var j: usize = 0;
                while j < package.units[u].items[i].bindings.len() {
                    let limit = table.scope(package.units[u], u+1, package.units[u].items[i]);
                    if apply_binding(table,u+1,package.units[u].items[i],limit,package.units[u].items[i].bindings[j],errors) { changed = true; }
                    if errors.len() > 0 { return; }
                    j += 1;
                }
                i += 1;
            }
            rank += 1;
        }
    }
}
