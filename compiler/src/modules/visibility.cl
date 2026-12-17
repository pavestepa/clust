use core.string.String;
use crate.modules.ModuleDecl;
use crate.diagnostic.Diagnostic;
use crate.source.Span;

// A restriction is always a prefix of the declaring module's path.
// Keep public access distinct from a restriction to the crate root.
pub fn restriction(item: ModuleDecl, path: Array<String>, var errors: Array<Diagnostic>): usize {
    var depth = path.len();
    if item.scope.len() == 0 { return if item.hidden { depth } else { 0 }; }
    var i: usize = 0;
    if item.scope[0].equals(String.new("crate")) { depth = 0; i = 1; }
    else if item.scope[0].equals(String.new("self")) { i = 1; }
    else {
        while i < item.scope.len() && item.scope[i].equals(String.new("super")) {
            if depth == 0 {
                errors.push(Diagnostic.new("E0501", String.new("visibility escapes the crate root"),
                    Span.new(item.span.source, item.span.start, item.span.end)));
                return 0;
            }
            depth -= 1;
            i += 1;
        }
    }
    while i < item.scope.len() {
        if depth >= path.len() || !path[depth].equals(item.scope[i]) {
            errors.push(Diagnostic.new("E0504", String.new("visibility must name an ancestor module"),
                Span.new(item.span.source, item.span.start, item.span.end)));
            return 0;
        }
        depth += 1;
        i += 1;
    }
    return depth;
}
