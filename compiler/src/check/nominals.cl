use core.string.String;
use core.option.Option;
use crate.modules.ModuleDecl;
use crate.types.SyntaxNode;
use crate.source.Span;
use crate.diagnostic.{Diagnostic,append_number};
use crate.expressions.{copy_node,copy_name};
use crate.loader.{site,contains};
use crate.signatures.{Bindings,generic_count,is_type};
use crate.constants.{Values,number_node};
use crate.captures.named;
use crate.value_types.{ValueType,invalid,fail,aggregate,primitive,fixed,callable};

pub fn definition(items: Array<ModuleDecl>, name: String): usize {
    var i: usize = 0;
    while i < items.len() {
        let k = items[i].node_tag;
        if (k==10 || k==14 || k==15 || k==19) && items[i].name.equals(name) { return i; }
        i += 1;
    }
    return items.len();
}

fn attribute(item: ModuleDecl, flag: u8): bool {
    var i: usize = 0;
    while i < item.attrs.len() {
        if item.attrs[i].flags == flag { return true; }
        i += 1;
    }
    return false;
}

fn class_type(item: ModuleDecl): bool { return item.node_tag==14 || item.node_tag==15; }

class Pending {
    pub id: usize;
    pub bindings: Bindings;
    pub key: String;
    pub depth: usize;
    new(id: usize, bindings: Bindings, key: String, depth: usize) {
        self.id = id;
        self.bindings = bindings;
        self.key = key;
        self.depth = depth;
    }
}

pub class Instance {
    pub handle: bool;
    pub arguments: Array<SyntaxNode>;
    pub ty: ValueType;
    pub declaration: usize;
    pub fields: Array<ValueType>;
    new(ty: ValueType, declaration: usize, fields: Array<ValueType>) {
        let arguments: Array<SyntaxNode> = [];
        self.arguments = arguments;
        self.ty = ty;
        self.handle = false;
        self.declaration = declaration;
        self.fields = fields;
    }
}

// Keep the shape behind a canonical type name. A large array stores its
// element once. Local projection and inference never parse a display string.
pub class Product {
    pub ty: ValueType;
    pub array: bool;
    pub fields: Array<ValueType>;
    pub length: usize;
    new(ty: ValueType, array: bool, fields: Array<ValueType>, length: usize) {
        self.ty = ty;
        self.array = array;
        self.fields = fields;
        self.length = length;
    }
}

pub class Callable {
    pub ty: ValueType;
    pub syntax: SyntaxNode;
    pub fields: Array<ValueType>;
    new(ty: ValueType, syntax: SyntaxNode, fields: Array<ValueType>) {
        self.ty = ty;
        self.syntax = syntax;
        self.fields = fields;
    }
}

// A representation describes the physical types of all fields (or of
// each variant tuple) for one nominal instantiation. The default instance
// stays immutable when different calls store different kinds of values.
pub class Representation {
    pub owner: usize;
    pub fields: Array<String>;
    pub nested: Array<usize>;
    new(owner: usize, fields: Array<String>, nested: Array<usize>) {
        self.owner = owner;
        self.nested = nested;
        self.fields = fields;
    }
}

pub class Registry {
    pub layouts: Array<Representation>;
    pub callables: Array<Callable>;
    pub products: Array<Product>;
    pub instances: Array<Instance>;
    pub markers: Array<ValueType>;
    pub descriptors: Array<String>;
    pub tasks: Array<String>;
    active: Array<String>;
    pending: Array<Pending>;
    default_depth: usize;
    pub constants: Values;
    new(constants: Values) {
        let instances: Array<Instance> = [];
        let active: Array<String> = [];
        let pending: Array<Pending> = [];
        self.instances = instances;
        let layouts: Array<Representation> = [];
        self.layouts = layouts;
        let products: Array<Product> = [];
        self.products = products;
        let markers: Array<ValueType> = [];
        self.markers = markers;
        let descriptors: Array<String> = [];
        self.descriptors = descriptors;
        let tasks: Array<String> = [];
        self.tasks = tasks;
        let callables: Array<Callable> = [];
        self.callables = callables;
        self.active = active;
        self.pending = pending;
        self.default_depth = 0;
        self.constants = constants;
    }

    pub fn field_type(self, owner: usize, layout: usize, field: usize): String {
        if layout!=0 && layout<=self.layouts.len() && self.layouts[layout-1].owner==owner {
            return copy_name(self.layouts[layout-1].fields[field]);
        }
        return copy_name(self.instances[owner].fields[field].name);
    }

    pub fn inner(self, layout: usize, field: usize): usize {
        if layout==0 || field>=self.layouts[layout-1].nested.len() { return 0; }
        return self.layouts[layout-1].nested[field];
    }

    pub fn combine(var self, stored: usize, requested: usize): usize {
        if requested==0 || requested==stored { return stored; }
        if stored==0 { return requested; }
        let owner = self.layouts[requested-1].owner;
        if self.layouts[stored-1].owner!=owner { return stored; }
        var result = stored;
        var i: usize = 0;
        while i<self.instances[owner].fields.len() {
            let key = self.field_type(owner,requested,i);
            let extra = self.inner(requested,i);
            if extra!=0 || !key.equals(self.instances[owner].fields[i].name) {
                let prior = self.inner(result,i);
                let child = self.combine(prior,extra);
                result = self.refine_field(owner,result,i,key,child);
            }
            i += 1;
        }
        return result;
    }

    pub fn refine(var self, owner: usize, layout: usize, field: usize, key: String): usize {
        return self.refine_field(owner,layout,field,key,0);
    }

    pub fn refine_field(var self, owner: usize, layout: usize, field: usize, key: String, child: usize): usize {
        var fields: Array<String> = [];
        var nested: Array<usize> = [];
        var i: usize = 0;
        var different = false;
        while i<self.instances[owner].fields.len() {
            let name = if i==field {copy_name(key)} else {self.field_type(owner,layout,i)};
            let storage = if i==field {child} else {self.inner(layout,i)};
            nested.push(storage);
            if storage!=0 || !name.equals(self.instances[owner].fields[i].name) { different = true; }
            fields.push(name);
            i += 1;
        }
        if !different { return 0; }
        i = 0;
        while i<self.layouts.len() {
            if self.layouts[i].owner==owner {
                var j: usize = 0;
                while j<fields.len() && nested[j]==self.layouts[i].nested[j] && fields[j].equals(self.layouts[i].fields[j]) { j += 1; }
                if j==fields.len() { return i+1; }
            }
            i += 1;
        }
        self.layouts.push(Representation.new(owner,fields,nested));
        return self.layouts.len();
    }

    pub fn subtype(self, expected: String, actual: String): bool {
        if !crate.poly_types.polymorphic(expected) || expected.equals(actual) { return false; }
        let family = self.find(expected);
        if family==self.instances.len() || self.instances[family].fields.len()==0 { return false; }
        let cases = self.find(self.instances[family].fields[0].name);
        if cases==self.instances.len() { return false; }
        var i: usize = 0;
        while i<self.instances[cases].fields.len() {
            let shape = self.shape(self.instances[cases].fields[i].name);
            if shape<self.products.len() && self.products[shape].fields.len()==1 &&
               crate.modes.compatible(self.products[shape].fields[0].name,actual,self) { return true; }
            i += 1;
        }
        return false;
    }

    pub fn c_record(self, key: String, items: Array<ModuleDecl>): bool {
        let id = self.find(key);
        return id<self.instances.len() && attribute(items[self.instances[id].declaration],6);
    }

    pub fn c_field(self, key: String, items: Array<ModuleDecl>): bool {
        let n = crate.hir.integer(key);
        if (n<12 && n!=4 && n!=10) || key.equals(String.new("f32")) || key.equals(String.new("f64")) ||
           crate.io_calls.pointer(key) || crate.io_calls.callback(key) { return true; }
        let shape = self.shape(key);
        if shape<self.products.len() && self.products[shape].array {
            return self.c_field(self.products[shape].fields[0].name,items);
        }
        return self.c_record(key,items);
    }

    pub fn memory_type(self, key: String, items: Array<ModuleDecl>): bool {
        if crate.io_calls.scalar(key) || crate.io_calls.pointer(key) || crate.io_calls.callback(key) || self.c_record(key,items) { return true; }
        let shape = self.shape(key);
        if shape<self.products.len() && self.products[shape].array && self.products[shape].length!=0 {
            return self.memory_type(self.products[shape].fields[0].name,items);
        }
        var i: usize = 0;
        while i<self.markers.len() {
            if self.markers[i].plain_marker && self.markers[i].name.equals(key) { return true; }
            i += 1;
        }
        return false;
    }

    pub fn scalar_result(self, key: String): bool {
        if key.equals(String.new("str")) || key.equals(String.new("()")) || crate.io_calls.scalar(key) { return true; }
        let id = self.shape(key);
        if id==self.products.len() { return false; }
        var i: usize = 0;
        while i<self.products[id].fields.len() {
            if !self.scalar_result(self.products[id].fields[i].name) { return false; }
            i += 1;
        }
        return true;
    }

    pub fn callable_index(self, key: String): usize {
        if key.len()<3 || key.at(0)!=102 || key.at(1)!=110 { return self.callables.len(); }
        var i: usize = 0;
        while i<self.callables.len() {
            if self.callables[i].ty.name.equals(key) { return i; }
            i += 1;
        }
        return i;
    }

    pub fn register(var self, ty: SyntaxNode, fields: Array<ValueType>): ValueType {
        let value = callable(ty,fields);
        if self.callable_index(value.name)==self.callables.len() {
            self.callables.push(Callable.new(value.duplicate(),ty,fields));
        }
        return value;
    }

    pub fn task_index(self, key: String): usize {
        if key.len()<7 || key.at(0)!=84 { return self.tasks.len(); }
        var i: usize = 0;
        while i<self.tasks.len() {
            if key.len()==self.tasks[i].len()+6 {
                var spelling = String.new("Task<");
                spelling.append_string(self.tasks[i]);
                spelling.append(">");
                if spelling.equals(key) { return i; }
            }
            i += 1;
        }
        return i;
    }

    pub fn handle(var self, result: String): ValueType {
        var name = String.new("Task<");
        name.append_string(result);
        name.append(">");
        if self.task_index(name)==self.tasks.len() { self.tasks.push(copy_name(result)); }
        return ValueType.new(name,8,8,false,false,false);
    }

    pub fn referent(self, key: String): usize {
        if key.len()<7 || key.at(0)!=118 { return self.descriptors.len(); }
        var i: usize = 0;
        while i<self.descriptors.len() {
            let name = self.descriptors[i];
            if key.len()==name.len()+6 {
                var spelling = String.new("view<");
                spelling.append_string(name);
                spelling.append(">");
                if spelling.equals(key) { return i; }
            }
            i += 1;
        }
        return i;
    }

    // A logical copy can still own storage. Such bindings need Take,
    // including the enclosing product when a nested field owns a handle.
    pub fn copies_storage(self, key: String): bool {
        if crate.shared_calls.handle(key) { return true; }
        let nominal = self.find(key);
        var i: usize = 0;
        if nominal<self.instances.len() {
            if !self.instances[nominal].ty.copyable { return false; }
            if self.instances[nominal].handle { return true; }
            while i<self.instances[nominal].fields.len() {
                if self.copies_storage(self.instances[nominal].fields[i].name) { return true; }
                i += 1;
            }
        }
        let product = self.shape(key);
        if product<self.products.len() && self.products[product].ty.copyable && self.products[product].length!=0 {
            while i<self.products[product].fields.len() {
                if self.copies_storage(self.products[product].fields[i].name) { return true; }
                i += 1;
            }
        }
        return false;
    }

    pub fn shape(self, key: String): usize {
        var i: usize = 0;
        while i < self.products.len() {
            if self.products[i].ty.name.equals(key) { return i; }
            i += 1;
        }
        return i;
    }

    pub fn tuple(var self, fields: Array<ValueType>, span: Span, var errors: Array<Diagnostic>): ValueType {
        let value = aggregate(fields,2,span,errors);
        if errors.len()==0 && self.shape(value.name)==self.products.len() {
            let count = fields.len();
            var saved: Array<ValueType> = [];
            var i: usize = 0;
            while i < count { saved.push(fields[i].duplicate()); i += 1; }
            self.products.push(Product.new(value.duplicate(),false,saved,count));
        }
        return value;
    }

    pub fn array(var self, element: ValueType, count: usize, span: Span, var errors: Array<Diagnostic>): ValueType {
        let value = fixed(element,count as u64,span,errors);
        if errors.len()==0 && self.shape(value.name)==self.products.len() {
            var fields: Array<ValueType> = [];
            fields.push(element.duplicate());
            self.products.push(Product.new(value.duplicate(),true,fields,count));
        }
        return value;
    }

    pub fn canonical(self, key: String, span: Span, var errors: Array<Diagnostic>): ValueType {
        if crate.io_calls.pointer(key) { return ValueType.new(copy_name(key),8,8,true,false,true); }
        if crate.shared_calls.handle(key) && crate.claims.shared_payload(key) { return ValueType.new(copy_name(key),8,8,true,false,false); }
        let signature = self.callable_index(key);
        if signature<self.callables.len() { return self.callables[signature].ty.duplicate(); }
        if self.task_index(key)<self.tasks.len() { return ValueType.new(copy_name(key),8,8,false,false,false); }
        let product = self.shape(key);
        if product < self.products.len() { return self.products[product].ty.duplicate(); }
        let id = self.find(key);
        if id < self.instances.len() { return self.instances[id].ty.duplicate(); }
        var j: usize = 0;
        while j < self.markers.len() {
            if self.markers[j].name.equals(key) { return self.markers[j].duplicate(); }
            j += 1;
        }
        if key.equals(String.new("()")) { return ValueType.new(copy_name(key),0,1,true,true,true); }
        let value = primitive(named(1,key,span));
        if value.name.len()!=0 { return value; }
        return fail(span,"E0900","unresolved element of an aggregate",errors);
    }

    pub fn find(self, key: String): usize {
        var i: usize = 0;
        while i < self.instances.len() {
            if self.instances[i].ty.name.equals(key) { return i; }
            i += 1;
        }
        return i;
    }

    fn component(var self, items: Array<ModuleDecl>, bindings: Bindings, node: SyntaxNode,
                 depth: usize, var errors: Array<Diagnostic>): ValueType {
        let source = bindings.apply(node,false);
        return self.resolve(items,source,depth,errors);
    }

    fn fields(var self, items: Array<ModuleDecl>, item: ModuleDecl, bindings: Bindings,
              depth: usize, var fields: Array<ValueType>, var errors: Array<Diagnostic>) {
        var i = generic_count(item.nodes);
        var names: Array<String> = [];
        while i < item.nodes.len() && errors.len()==0 {
            let k = item.nodes[i].kind;
            if item.node_tag==10 {
                if contains(names,item.nodes[i].names[0]) {
                    errors.push(Diagnostic.new("E0301",String.new("duplicate enum variant"),site(item.nodes[i].span)));
                    return;
                }
                names.push(copy_name(item.nodes[i].names[0]));
                var parts: Array<ValueType> = [];
                if k==8 {
                    var seen: Array<String> = [];
                    var j: usize = 1;
                    while j < item.nodes[i].names.len() {
                        if contains(seen,item.nodes[i].names[j]) {
                            errors.push(Diagnostic.new("E0301",String.new("duplicate variant field"),site(item.nodes[i].span)));
                            return;
                        }
                        seen.push(copy_name(item.nodes[i].names[j]));
                        j += 1;
                    }
                }
                var j: usize = 0;
                while j < item.nodes[i].children.len() && errors.len()==0 {
                    parts.push(self.component(items,bindings,item.nodes[i].children[j],depth,errors));
                    j += 1;
                }
                fields.push(self.tuple(parts,item.span,errors));
            } else if k==54 && (item.nodes[i].flags & 2)==0 {
                if contains(names,item.nodes[i].names[0]) {
                    errors.push(Diagnostic.new("E0301",String.new("duplicate field"),site(item.nodes[i].span)));
                    return;
                }
                names.push(copy_name(item.nodes[i].names[0]));
                fields.push(self.component(items,bindings,item.nodes[i].children[0],depth,errors));
            } else if k==54 || (!class_type(item) && !is_type(k)) {
                errors.push(Diagnostic.new("E0900",String.new("struct methods and destructors require ownership checking"),site(item.span)));
            }
            i += 1;
        }
    }

    fn complete(var self, items: Array<ModuleDecl>, id: usize, key: String, bindings: Bindings, depth: usize,
                var errors: Array<Diagnostic>): ValueType {
        self.active.push(copy_name(key));
        var fields: Array<ValueType> = [];
        self.fields(items,items[id],bindings,depth+1,fields,errors);
        self.active.pop();
        if errors.len()!=0 { return invalid(); }
        let k = items[id].node_tag;
        let record = k==19 && attribute(items[id],6);
        if record {
            var field: usize = 0;
            while field<fields.len() {
                if !self.c_field(fields[field].name,items) || fields[field].size==0 {
                    return fail(items[id].nodes[field].span,"E0505","repr(C) requires fixed-width scalars, pointers, fixed arrays or C records",errors);
                }
                field += 1;
            }
        }
        let copyable = record || attribute(items[id],2);
        let explicit = record || attribute(items[id],2);
        let shape = aggregate(fields,k,items[id].span,errors);
        if errors.len()!=0 { return invalid(); }
        if explicit && !shape.explicit {
            if k==10 { return fail(items[id].span,"E0373","Copy requires Copy variant payloads",errors); }
            return fail(items[id].span,"E0373","Copy requires Copy fields",errors);
        }
        if copyable && !shape.copyable {
            if class_type(items[id]) { return fail(items[id].span,"E0373","Copy class requires Copy fields",errors); }
            return fail(items[id].span,"E0373","Copy aggregate requires Copy fields",errors);
        }
        let handle = class_type(items[id]);
        let payload = k==10 && shape.payload || (k==19 && copyable && shape.payload);
        let size: u64 = if handle { 8 } else { shape.size };
        let align: u64 = if handle { 8 } else { shape.align };
        let result = ValueType.new(copy_name(key),size,align,copyable,payload,explicit);
        var instance = Instance.new(result.duplicate(),id,fields);
        instance.handle = handle;
        var i: usize = 0;
        while i < generic_count(items[id].nodes) {
            let kind: u8 = if items[id].nodes[i].kind==5 {11} else {1};
            let variable = named(kind,items[id].nodes[i].names[0],items[id].nodes[i].span);
            instance.arguments.push(bindings.apply(variable,false));
            i += 1;
        }
        let index = self.find(key);
        if index < self.instances.len() { self.instances.set(index,instance); }
        else { self.instances.push(instance); }
        crate.claims.implementation(items,items[id],bindings,self.constants,errors);
        return result;
    }

    fn resolve_nominal(var self, items: Array<ModuleDecl>, id: usize, ty: SyntaxNode, depth: usize, var errors: Array<Diagnostic>): ValueType {
        let count = generic_count(items[id].nodes);
        if ty.children.len()>count { return fail(ty.span,"E0370","too many type arguments",errors); }
        var bindings = Bindings.new();
        var key = copy_name(items[id].name);
        var arguments: Array<ValueType> = [];
        var names: Array<String> = [];
        var i: usize = 0;
        while i < count {
            if contains(names,items[id].nodes[i].names[0]) {
                return fail(items[id].nodes[i].span,"E0301","duplicate generic parameter",errors);
            }
            names.push(copy_name(items[id].nodes[i].names[0]));
            if i==0 { key.append("<"); } else { key.append(","); }
            let constant = items[id].nodes[i].kind==5;
            if i >= ty.children.len() && items[id].nodes[i].flags==0 {
                if constant { return fail(ty.span,"E0371","missing const generic argument",errors); }
                return fail(ty.span,"E0371","missing generic type argument",errors);
            }
            let supplied = if i < ty.children.len() { copy_node(ty.children[i]) }
                else { copy_node(items[id].nodes[i].children[items[id].nodes[i].children.len()-1]) };
            if constant {
                if is_type(supplied.kind) && (supplied.kind!=1 || supplied.children.len()!=0 || supplied.names.len()!=1) {
                    return fail(ty.span,"E0370","expected const argument",errors);
                }
                let arg = if supplied.kind==1 { named(11,supplied.names[0],ty.span) } else { copy_node(supplied) };
                let value = self.constants.eval(bindings.apply(arg,false),11,errors);
                if value.error!=0 { return fail(arg.span,"E0330","unsupported constant argument",errors); }
                append_number(key,value.raw as usize);
                bindings.add(items[id].nodes[i].names[0],number_node(value,arg.span));
            } else {
                if !is_type(supplied.kind) { return fail(ty.span,"E0370","expected type argument",errors); }
                let arg = bindings.apply(supplied,false);
                let defaulted = i >= ty.children.len();
                if defaulted {
                    if self.default_depth>=32 {
                        return fail(ty.span,"E0350","recursive inline type or type nesting limit",errors);
                    }
                    self.default_depth += 1;
                }
                let actual = self.resolve(items,arg,depth,errors);
                if defaulted { self.default_depth -= 1; }
                if errors.len()!=0 { return invalid(); }
                key.append_string(actual.name);
                arguments.push(actual);
                bindings.add(items[id].nodes[i].names[0],arg);
            }
            i += 1;
        }
        if count>0 {
            key.append(">");
            let assumptions: Array<SyntaxNode> = [];
            crate.claims.constraints(items,items[id].nodes,bindings,arguments,self,assumptions,errors);
            if errors.len()!=0 { return invalid(); }
        }
        let index = self.find(key);
        if index < self.instances.len() { return self.instances[index].ty.duplicate(); }
        if depth>=32 || contains(self.active,key) {
            return fail(ty.span,"E0350","recursive inline type or type nesting limit",errors);
        }
        if class_type(items[id]) {
            let handle = ValueType.new(copy_name(key),8,8,attribute(items[id],2),false,attribute(items[id],2));
            let fields: Array<ValueType> = [];
            self.instances.push(Instance.new(handle.duplicate(),id,fields));
            if self.active.len()>0 {
                self.pending.push(Pending.new(id,bindings,copy_name(key),depth));
                return handle;
            }
        }
        let result = self.complete(items,id,key,bindings,depth,errors);
        while self.active.len()==0 && self.pending.len()>0 && errors.len()==0 {
            match self.pending.pop() {
                Option.Some(job) => { let built = self.complete(items,job.id,job.key,job.bindings,job.depth,errors); },
                Option.None => { assert(false); },
            };
        }
        return result;
    }

    pub fn resolve(var self, items: Array<ModuleDecl>, ty: SyntaxNode, depth: usize, var errors: Array<Diagnostic>): ValueType {
        if errors.len()!=0 { return invalid(); }
        if ty.kind==1 && ty.names.len()==1 {
            if ty.children.len()==0 && ty.names[0].len()>0 && ty.names[0].at(ty.names[0].len()-1)==62 {
                let concrete = self.find(ty.names[0]);
                if concrete<self.instances.len() { return self.instances[concrete].ty.duplicate(); }
            }
            if ty.children.len()==0 && crate.io_calls.pointer(ty.names[0]) { return self.canonical(ty.names[0],ty.span,errors); }
            if ty.children.len()==0 && self.callable_index(ty.names[0])<self.callables.len() {
                return self.canonical(ty.names[0],ty.span,errors);
            }
            if ty.children.len()==0 && ty.names[0].len()>0 && (ty.names[0].at(0)==40 || ty.names[0].at(0)==123) {
                return self.canonical(ty.names[0],ty.span,errors);
            }
            if ty.children.len()==0 && ty.names[0].len()>0 && ty.names[0].at(0)==36 {
                var j: usize = 0;
                while j < self.markers.len() {
                    if self.markers[j].name.equals(ty.names[0]) { return self.markers[j].duplicate(); }
                    j += 1;
                }
            }
            if crate.cells.shared_type(ty) {
                if !crate.claims.shared_payload(ty.names[0]) {
                    return fail(ty.span,"E0318","shared requires integer or boolean fields",errors);
                }
                return ValueType.new(copy_name(ty.names[0]),8,8,true,false,false);
            }
            if ty.names[0].equals(String.new("Task")) {
                if ty.children.len()!=1 || !is_type(ty.children[0].kind) {
                    return fail(ty.span,"E0318","Task requires one result type",errors);
                }
                let child = self.resolve(items,ty.children[0],depth,errors);
                // Copy parameters are opaque while auditing the generic body.
                // Recheck the full payload at each concrete instantiation.
                var allowed = child.payload;
                var marker: usize = 0;
                while !allowed && child.copyable && marker<self.markers.len() {
                    allowed = self.markers[marker].name.equals(child.name);
                    marker += 1;
                }
                if !allowed {
                    return fail(ty.span,"E0318","task results currently require plain data without ownership or raw provenance",errors);
                }
                return self.handle(child.name);
            }
            if ty.children.len()==0 {
                let plain = primitive(ty);
                if plain.name.len()>0 { return plain; }
            }
            let id = definition(items,ty.names[0]);
            if id < items.len() { return self.resolve_nominal(items,id,ty,depth,errors); }
            if ty.children.len()!=0 {
                var message = String.new("unknown type '");
                message.append_string(ty.names[0]);
                message.append("'");
                errors.push(Diagnostic.new("E0310",message,site(ty.span)));
                return invalid();
            }
            return fail(ty.span,"E0900","named type resolution is not implemented yet",errors);
        }
        if ty.kind==2 || ty.kind==3 {
            var fields: Array<ValueType> = [];
            var i: usize = 0;
            while i < ty.children.len() && errors.len()==0 { fields.push(self.resolve(items,ty.children[i],depth,errors)); i += 1; }
            if errors.len()>0 { return invalid(); }
            if ty.kind==2 { return self.tuple(fields,ty.span,errors); }
            if (ty.flags & 16)!=0 {
                if (ty.flags & 7)!=1 { return fail(ty.span,"E0507","expected a synchronous C callback",errors); }
                i = 0;
                while i<fields.len() {
                    let unit = i+1==fields.len() && fields[i].name.equals(String.new("()"));
                    if (ty.children[i].flags & 8)!=0 || (!unit && !crate.io_calls.callback_value(fields[i].name)) {
                        return fail(ty.children[i].span,"E0507","expected a C callback pointer or 32/64-bit integer value",errors);
                    }
                    i += 1;
                }
            }
            return self.register(copy_node(ty),fields);
        }
        if ty.kind==9 {
            let value = self.constants.eval(ty.children[1],11,errors);
            if value.error!=0 { return fail(ty.children[1].span,"E0330","unsupported array length",errors); }
            let element = self.resolve(items,ty.children[0],depth,errors);
            return self.array(element,value.raw as usize,ty.span,errors);
        }
        if ty.kind==58 {
            // A pointer cuts the layout dependency of a recursive C record.
            let child = ty.children[0];
            if child.kind==1 && child.names.len()==1 && child.children.len()==0 && contains(self.active,child.names[0]) {
                let owner = definition(items,child.names[0]);
                if owner<items.len() && attribute(items[owner],6) {
                    let key = crate.poly_types.prefixed(if (ty.flags & 1)!=0 {"*true"} else {"*false"},child.names[0]);
                    return ValueType.new(key,8,8,true,false,true);
                }
            }
            let element = self.resolve(items,ty.children[0],depth,errors);
            var name = if (ty.flags & 1)!=0 { String.new("*true") } else { String.new("*false") };
            name.append_string(element.name);
            return ValueType.new(name,8,8,true,false,true);
        }
        return fail(ty.span,"E0900","this type requires a later checker stage",errors);
    }

    pub fn collect(var self, items: Array<ModuleDecl>, var errors: Array<Diagnostic>) {
        if errors.len()!=0 { return; }
        crate.claims.declarations(items,errors);
        var i: usize = 0;
        while i < items.len() && errors.len()==0 {
            let k = items[i].node_tag;
            if (k==10 || k==14 || k==15 || k==19) && generic_count(items[i].nodes)==0 {
                let ty = named(1,items[i].name,items[i].span);
                let resolved = self.resolve(items,ty,0,errors);
            }
            i += 1;
        }
    }
}
