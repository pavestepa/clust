// Definite field initialization of a constructor receiver. Only normal
// successors can finish construction. A borrowed alias is resolved at the
// instruction where it is used, including writes through a captured place.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.diagnostic.Diagnostic;
use crate.hir.Node;
use crate.loader.site;
use crate.provenance.Flow;
use crate.nominals.Registry;
use crate.modules.ModuleDecl;

pub fn method(name: String, suffix: String): bool {
    var end = name.len();
    while end>0 && name.at(end-1)!=46 { end -= 1; }
    if end==0 || end+suffix.len()>name.len() { return false; }
    var i: usize = 0;
    while i<suffix.len() {
        if name.at(end+i)!=suffix.at(i) { return false; }
        i += 1;
    }
    end += i;
    return end==name.len() || (end+1<name.len() && name.at(end)==36 &&
        (name.at(end+1)==103 || name.at(end+1)==101));
}

class Fields {
    pub names: Array<String>;
    pub initialized: Array<bool>;
    seen: Array<bool>;
    pub receiver: usize;
    new(body: Builder, owner: ModuleDecl) {
        self.receiver = body.parameters[0];
        var names: Array<String> = [];
        var i: usize = 0;
        while i<owner.nodes.len() {
            if owner.nodes[i].kind==54 { names.push(crate.expressions.copy_name(owner.nodes[i].names[0])); }
            i += 1;
        }
        var seen: Array<bool> = [];
        var initialized: Array<bool> = [];
        while seen.len()<body.blocks.len() { let entry = seen.len()==0; seen.push(entry); }
        while initialized.len()<body.blocks.len()*names.len() { initialized.push(false); }
        self.names = names;
        self.initialized = initialized;
        self.seen = seen;
    }

    fn send(var self, predecessor: usize, target: usize, field: usize, var queue: Array<usize>) {
        var changed = !self.seen[target];
        var i: usize = 0;
        while i<self.names.len() {
            let at = target*self.names.len()+i;
            let value = (field==i || self.initialized[predecessor*self.names.len()+i]) &&
                        (!self.seen[target] || self.initialized[at]);
            if self.initialized[at]!=value {
                self.initialized[at] = value;
                changed = true;
            }
            i += 1;
        }
        self.seen[target] = true;
        if changed { queue.push(target); }
    }

    pub fn analyze(var self, body: Builder, flow: Flow) {
        var queue: Array<usize> = [0];
        var i: usize = 0;
        while i<queue.len() {
            let id = queue[i];
            i += 1;
            let block = body.blocks[id];
            if block.kind<3 { continue; }
            var field = self.names.len();
            if block.kind==7 && block.op!=4 && block.op!=12 && block.op!=18 {
                let targets = flow.resolve(id,block.target);
                if targets.places.len()==1 {
                    let place = targets.places[0];
                    if place.slot==self.receiver && place.children.len()==1 && place.children[0].kind==2 {
                        field = place.children[0].slot;
                    }
                }
            }
            self.send(id,block.next,field,queue);
            if block.kind==4 { self.send(id,block.other,field,queue); }
        }
    }

    fn complete(self, id: usize, block: Block, var errors: Array<Diagnostic>) {
        var names = String.new("");
        var i: usize = 0;
        while i<self.names.len() {
            if !self.initialized[id*self.names.len()+i] {
                if names.len()!=0 { names.append(", "); }
                names.append_string(self.names[i]);
            }
            i += 1;
        }
        if names.len()!=0 {
            var message = String.new("constructor target is not fully initialized; missing fields: ");
            message.append_string(names);
            errors.push(Diagnostic.new("E0393",message,site(block.span)));
        }
    }

    fn require(self, id: usize, block: Block, target: Node, address: bool, alias: bool, var errors: Array<Diagnostic>) {
        if target.slot!=self.receiver || errors.len()!=0 { return; }
        if target.children.len()==0 {
            if !address && !alias { self.complete(id,block,errors); }
        } else if target.children[0].kind==2 && (!address || target.children.len()>1) {
            let field = target.children[0].slot;
            if field<self.names.len() && !self.initialized[id*self.names.len()+field] {
                var message = String.new("constructor reads uninitialized field '");
                message.append_string(self.names[field]);
                message.append("'");
                errors.push(Diagnostic.new("E0393",message,site(block.span)));
            }
        }
    }

    fn read(self, flow: Flow, id: usize, block: Block, place: Node, address: bool, alias: bool, var errors: Array<Diagnostic>) {
        if place.kind!=2 || errors.len()!=0 { return; }
        let targets = flow.resolve(id,place);
        var i: usize = 0;
        while i<targets.places.len() {
            self.require(id,block,targets.places[i],address,alias,errors);
            i += 1;
        }
    }

    fn argument(self, flow: Flow, id: usize, block: Block, place: Node, var errors: Array<Diagnostic>) {
        if place.kind==3 { return; }
        self.read(flow,id,block,place,false,false,errors);
        let row = flow.rows[id];
        var i: usize = 0;
        while i<row.paths.len() && errors.len()==0 {
            if crate.provenance.compatible(place,row.paths[i]) {
                let origins = flow.origins[row.loans[i]];
                var j: usize = 0;
                while j<origins.places.len() {
                    self.require(id,block,origins.places[j],false,false,errors);
                    j += 1;
                }
            }
            i += 1;
        }
    }

    pub fn check(self, body: Builder, flow: Flow, var errors: Array<Diagnostic>) {
        var id: usize = 0;
        while id<body.blocks.len() && errors.len()==0 {
            if !self.seen[id] { id += 1; continue; }
            let block = body.blocks[id];
            if block.kind==2 { self.complete(id,block,errors); }
            if block.kind==6 || block.kind==7 { self.read(flow,id,block,block.target,true,false,errors); }
            if block.kind==7 {
                let op = block.op;
                if op==8 || op==20 {
                    var i: usize = if op==20 {1} else {0};
                    while i<block.args.len() && errors.len()==0 {
                        self.argument(flow,id,block,block.args[i],errors);
                        i += 1;
                    }
                } else if op==2 || op==3 || op==4 || op==11 || op==12 || op==13 || op==17 || op==18 {
                    self.read(flow,id,block,block.args[0],op==12,op==4 || op==17,errors);
                    if op==13 { self.read(flow,id,block,block.args[1],false,false,errors); }
                }
            }
            id += 1;
        }
    }
}

pub fn validate(functions: Array<Node>, graphs: Array<Builder>, summaries: Array<crate.returns.Fact>,
                writes: Array<crate.returns.Fact>, types: Registry, items: Array<ModuleDecl>, var errors: Array<Diagnostic>) {
    let init = String.new("$init");
    var i: usize = 0;
    while i<functions.len() && errors.len()==0 {
        let body = graphs[i];
        if method(functions[i].name,init) && body.parameters.len()!=0 {
            let receiver = body.locals[body.parameters[0]];
            let owner = types.find(receiver.ty);
            if owner<types.instances.len() && types.instances[owner].handle && types.instances[owner].fields.len()!=0 {
                let declaration = items[types.instances[owner].declaration];
                var fields = Fields.new(body,declaration);
                let flow = Flow.new(body,summaries,writes,types,items);
                fields.analyze(body,flow);
                fields.check(body,flow,errors);
            }
        }
        i += 1;
    }
}

// A destructor may update a field, but replacing the entire finalizing
// receiver would re-enter its own cleanup. Follow mutable parameters across
// calls. A visited (function, parameter) pair closes recursive paths.
fn whole(flow: Flow, id: usize, path: Node, receiver: usize): bool {
    if path.kind!=2 { return false; }
    let origins = flow.resolve(id,path);
    var i: usize = 0;
    while i<origins.places.len() {
        let place = origins.places[i];
        if place.slot==receiver && place.children.len()==0 { return true; }
        i += 1;
    }
    return false;
}

pub fn replaces(root: usize, graphs: Array<Builder>, summaries: Array<crate.returns.Fact>,
                writes: Array<crate.returns.Fact>, types: Registry, items: Array<ModuleDecl>): bool {
    return replaces_parameter(root,0,graphs,summaries,writes,types,items);
}

pub fn replaces_parameter(root: usize, position: usize, graphs: Array<Builder>, summaries: Array<crate.returns.Fact>,
                          writes: Array<crate.returns.Fact>, types: Registry, items: Array<ModuleDecl>): bool {
    var functions: Array<usize> = [root];
    var params: Array<usize> = [position];
    var cursor: usize = 0;
    while cursor<functions.len() {
        let body = graphs[functions[cursor]];
        let receiver = body.parameters[params[cursor]];
        let flow = Flow.new(body,summaries,writes,types,items);
        cursor += 1;
        var id: usize = 0;
        while id<body.blocks.len() {
            let block = body.blocks[id];
            if block.kind==7 {
                if block.target.children.len()!=0 && block.op!=4 && block.op!=12 && block.op!=18 &&
                   whole(flow,id,block.target,receiver) { return true; }
                if block.op==8 || block.op==20 {
                    let first: usize = if block.op==20 {1} else {0};
                    var targets = crate.flow.Callees.new(block);
                    while targets.more {
                        let target = targets.next(block);
                        let callee = graphs[target];
                        var i: usize = 0;
                        while i<callee.parameters.len() {
                            if (callee.locals[callee.parameters[i]].flags & 3)==2 && whole(flow,id,block.args[i+first],receiver) {
                                var seen: usize = 0;
                                while seen<functions.len() && (functions[seen]!=target || params[seen]!=i) { seen += 1; }
                                if seen==functions.len() {
                                    functions.push(target);
                                    params.push(i);
                                }
                            }
                            i += 1;
                        }
                    }
                }
            }
            id += 1;
        }
    }
    return false;
}
