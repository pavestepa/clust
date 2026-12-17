use crate.modules.ModuleDecl;
use crate.diagnostic.Diagnostic;

// Keep this sequence identical for file and overlay inputs. Later phases
// can only see a complete closure-converted module without earlier errors.
pub fn application(items: Array<ModuleDecl>, var output: Array<ModuleDecl>, var errors: Array<Diagnostic>) {
    if errors.len() == 0 { crate.closures.prepare(items,output,errors); }
    if errors.len() == 0 { crate.hierarchy.validate(output,errors); }
    if errors.len() == 0 { crate.construction.validate(output,errors); }
}

pub fn inner(items: Array<ModuleDecl>, var output: Array<ModuleDecl>, var symbols: Array<crate.adapters.Symbol>, var errors: Array<Diagnostic>) {
    var outer: Array<ModuleDecl> = [];
    application(items,outer,errors);
    if errors.len() > 0 { return; }
    var closures: Array<ModuleDecl> = [];
    crate.closures.prepare(outer,closures,errors);
    if errors.len() > 0 { return; }
    var functions: Array<ModuleDecl> = [];
    crate.adapters.prepare(closures,functions,symbols,errors);
    if errors.len() > 0 { return; }
    crate.interfaces.prepare(functions,output);
    crate.hierarchy.validate(output,errors);
}

pub fn defaults(items: Array<ModuleDecl>, var output: Array<ModuleDecl>, var symbols: Array<crate.adapters.Symbol>, var errors: Array<Diagnostic>) {
    var prepared: Array<ModuleDecl> = [];
    inner(items,prepared,symbols,errors);
    if errors.len()==0 { crate.defaults.prepare(prepared,output,errors); }
}

pub fn bases(items: Array<ModuleDecl>, var output: Array<ModuleDecl>, var symbols: Array<crate.adapters.Symbol>, var errors: Array<Diagnostic>) {
    var prepared: Array<ModuleDecl> = [];
    defaults(items,prepared,symbols,errors);
    if errors.len()==0 { crate.bases.prepare(prepared,output,errors); }
}

pub fn declarations(items: Array<ModuleDecl>, var output: Array<ModuleDecl>, var symbols: Array<crate.adapters.Symbol>, var errors: Array<Diagnostic>) {
    var inherited: Array<ModuleDecl> = [];
    bases(items,inherited,symbols,errors);
    if errors.len()!=0 { return; }
    var dispatch: Array<ModuleDecl> = [];
    crate.polymorphism.prepare(inherited,dispatch,errors);
    if errors.len()==0 { crate.methods.prepare(dispatch,output,errors); }
}
