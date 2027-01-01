// Module-level output has three independently ordered collections.
// Literals get IDs on first use and definitions in byte order. Declarations
// are sorted and unique. Fault sites retain instruction order.
use core.string.String;
use crate.loader.{before,contains};
use crate.diagnostic.{append_name,append_number};
use crate.expressions.copy_name;
use crate.source.{Source,Span};
use crate.ir_text.{id,ir_bytes};

pub class Observers {
    pub keys: Array<String>;
    pub layouts: Array<usize>;
    pub done: Array<bool>;
    pub families: bool;

    new() {
        let keys: Array<String> = [];
        self.keys = keys;
        let layouts: Array<usize> = [];
        self.layouts = layouts;
        let done: Array<bool> = [];
        self.done = done;
        self.families = false;
    }
}

class Origin {
    pub file: usize;
    pub detail: usize;
    new(file: usize, detail: usize) {
        self.file = file;
        self.detail = detail;
    }
}

fn position(entries: Array<String>, order: Array<usize>, value: String): usize {
    var lo: usize = 0;
    var hi = order.len();
    while lo<hi {
        let mid = lo+(hi-lo)/2;
        if before(entries[order[mid]],value) { lo = mid+1; }
        else { hi = mid; }
    }
    return lo;
}

class Pool {
    pub entries: Array<String>;
    pub order: Array<usize>;
    new() {
        let entries: Array<String> = [];
        let order: Array<usize> = [];
        self.entries = entries;
        self.order = order;
    }

    pub fn intern(var self, value: String): usize {
        let pos = position(self.entries,self.order,value);
        if pos<self.order.len() && self.entries[self.order[pos]].equals(value) { return self.order[pos]; }
        let index = self.entries.len();
        self.entries.push(copy_name(value));
        var i = self.order.len();
        self.order.push(index);
        while i>pos {
            let previous = self.order[i-1];
            self.order[i] = previous;
            i -= 1;
        }
        self.order[pos] = index;
        return index;
    }
}

fn append_literal(var out: String, index: usize, text: String) {
    out.append("@str.");
    append_number(out,index);
    out.append(" = private unnamed_addr constant [");
    append_number(out,text.len());
    out.append(" x i8] c\"");
    out.append_string(ir_bytes(text));
    out.append("\"\n");
}

fn descriptor(var out: String, index: usize, width: str, length: usize) {
    out.append("ptr @str.");
    append_number(out,index);
    out.append(", ");
    out.append(width);
    out.append(" ");
    append_number(out,length);
}

// Only the checked export may use the foreign transfer ABI. Model scratch
// buffers stay within the synchronous caller that owns their storage.
pub class Storage {
    pub snapshots: Array<crate.puro_snapshots.Variant>;
    pub snapshot_calls: Array<crate.puro_snapshots.Call>;
    pub snapshot_variant: usize;
    pub models: Array<u8>;
    pub transfers: Array<crate.seal_buffers.Transfer>;
    pub leases: Array<crate.puro_lifetimes.Lease>;
    pub bulk: u8;
    pub rows: Array<usize>;
    new() {
        let snapshots: Array<crate.puro_snapshots.Variant> = [];
        let snapshot_calls: Array<crate.puro_snapshots.Call> = [];
        self.snapshots = snapshots;
        self.snapshot_calls = snapshot_calls;
        self.snapshot_variant = 0;
        let transfers: Array<crate.seal_buffers.Transfer> = [];
        let leases: Array<crate.puro_lifetimes.Lease> = [];
        let models: Array<u8> = [];
        self.models = models;
        self.transfers = transfers;
        self.leases = leases;
        self.bulk = 0;
        let rows: Array<usize> = [];
        self.rows = rows;
    }
}

pub class Module {
    pub body: String;
    pub glue: String;
    pub error: String;
    pub executable: bool;
    // Object emission defers archive selection. Native I/O requires ABI v3.
    pub runtime: bool;
    pub native_io: bool;
    pub text_runtime: bool;
    pub observers: Observers;
    pub parts: Array<crate.ir_composite.Parts>;
    pub helpers: usize;
    pub frames: crate.puro_frames.Slots;
    pub bytes: Array<u8>;
    pub reductions: Array<usize>;
    pub tuples: crate.puro_tuples.Layouts;
    pub identities: Array<crate.puro_identity.Site>;
    pub loops: Array<crate.puro_ranges.Plan>;
    pub forward: Array<crate.puro_regions.Use>;
    pub readers: Array<bool>;
    pub streams: Array<crate.puro_stream.Stream>;
    pub columns: Array<crate.puro_columns.Column>;
    pub packed: Array<usize>;
    pub variants: Array<crate.puro_columns.Access>;
    pub variant: usize;
    pub reader: usize;
    pub pools: Array<crate.puro_arena.Pool>;
    pub regions: Array<crate.puro_regions.Region>;
    pub accesses: Array<crate.puro_regions.Use>;
    pub sized: Array<usize>;
    pub inline: Array<bool>;
    pub records: Array<crate.ir_types.Record>;
    pub bounds: Array<u8>;
    pub helper_effects: Array<u8>;
    pub compact_methods: Array<usize>;
    pub turns: Array<u8>;
    pub storage: Storage;
    pub bounded_output: bool;
    pub logical: Array<u8>;
    pub mode: u8;
    pub explain: bool;
    pub explanation: String;
    pub checked: bool;
    pub arm64: bool;
    pub tag: usize;
    pub metadata: String;
    pub may_fault: Array<bool>;
    pub workers: Array<bool>;
    pub resumable: Array<bool>;
    pub views: Array<bool>;
    pub drop_keys: Array<String>;
    pub required: Array<usize>;
    pub discovered: Array<usize>;
    pub drop_layouts: Array<usize>;
    pub drop_ids: Array<usize>;
    pub libraries: Array<String>;
    pub pending: Array<usize>;
    declarations: Pool;
    literals: Pool;
    origins: Array<Origin>;
    sites: String;
    count: usize;
    pending_sites: Array<Span>;
    disjoint: Array<bool>;

    new() {
        let libraries: Array<String> = [];
        let pending: Array<usize> = [];
        let origins: Array<Origin> = [];
        self.libraries = libraries;
        self.pending = pending;
        self.origins = origins;
        self.executable = false;
        self.runtime = false;
        self.native_io = false;
        self.text_runtime = false;
        let parts: Array<crate.ir_composite.Parts> = [];
        self.parts = parts;

        self.observers = Observers.new();
        self.helpers = 0;
        self.frames = crate.puro_frames.Slots.new();
        let inline: Array<bool> = [];
        self.inline = inline;
        let regions: Array<crate.puro_regions.Region> = [];
        let accesses: Array<crate.puro_regions.Use> = [];
        let sized: Array<usize> = [];
        let forward: Array<crate.puro_regions.Use> = [];
        self.forward = forward;
        let readers: Array<bool> = [];
        self.readers = readers;
        let streams: Array<crate.puro_stream.Stream> = [];
        self.streams = streams;
        let columns: Array<crate.puro_columns.Column> = [];
        let packed: Array<usize> = [];
        let variants: Array<crate.puro_columns.Access> = [];
        self.columns = columns;
        self.packed = packed;
        self.variants = variants;
        self.variant = 0;
        self.reader = 0;
        let pools: Array<crate.puro_arena.Pool> = [];
        self.pools = pools;
        self.regions = regions;
        self.accesses = accesses;
        self.sized = sized;
        let loops: Array<crate.puro_ranges.Plan> = [];
        self.loops = loops;
        let identities: Array<crate.puro_identity.Site> = [];
        self.identities = identities;
        let reductions: Array<usize> = [];
        self.reductions = reductions;
        self.tuples = crate.puro_tuples.Layouts.new();
        let bytes: Array<u8> = [];
        self.bytes = bytes;
        let records: Array<crate.ir_types.Record> = [];
        self.records = records;
        let logical: Array<u8> = [];
        self.logical = logical;
        let turns: Array<u8> = [];
        self.turns = turns;
        self.storage = Storage.new();
        self.bounded_output = false;
        let bounds: Array<u8> = [];
        self.bounds = bounds;
        let helper_effects: Array<u8> = [];
        self.helper_effects = helper_effects;
        let compact_methods: Array<usize> = [];
        self.compact_methods = compact_methods;
        self.mode = 0;
        self.explain = false;
        self.explanation = String.new("");
        self.checked = true;
        self.arm64 = false;
        self.tag = 0;
        self.metadata = String.new("");
        let may_fault: Array<bool> = [];
        self.may_fault = may_fault;
        let views: Array<bool> = [];
        let workers: Array<bool> = [];
        self.workers = workers;
        let resumable: Array<bool> = [];
        self.resumable = resumable;
        self.views = views;
        let drop_keys: Array<String> = [];
        let drop_ids: Array<usize> = [];
        self.drop_keys = drop_keys;
        let required: Array<usize> = [];
        let drop_layouts: Array<usize> = [];
        self.drop_layouts = drop_layouts;
        self.required = required;
        let discovered: Array<usize> = [];
        self.discovered = discovered;
        self.drop_ids = drop_ids;
        self.error = String.new("");
        self.body = String.new("declare void @abort() noreturn\n");
        self.body.append("@clust.fault_site = internal thread_local global ptr null\n");
        self.body.append("define internal void @clust.fault(ptr %site) cold noinline {\n");
        self.body.append("%old = load ptr, ptr @clust.fault_site\n%first = icmp eq ptr %old, null\n");
        self.body.append("br i1 %first, label %store, label %done\nstore:\n");
        self.body.append("store ptr %site, ptr @clust.fault_site\nbr label %done\ndone:\nret void\n}\n");
        self.glue = String.new("");
        self.sites = String.new("");
        self.count = 0;
        let pending_sites: Array<Span> = [];
        let disjoint: Array<bool> = [];
        self.pending_sites = pending_sites;
        self.disjoint = disjoint;
        self.declarations = Pool.new();
        self.literals = Pool.new();
    }

    // Zero denotes a trivial drop. Real function indices are offset by one.
    pub fn tracked(self, key: String, layout: usize): usize {
        var i: usize = 0;
        while i<self.observers.keys.len() {
            if self.observers.layouts[i]==layout && self.observers.keys[i].equals(key) { return i+1; }
            i += 1;
        }
        return 0;
    }

    pub fn drop_for(self, key: String): usize { return self.layout_drop(key,0); }

    pub fn layout_drop(self, key: String, layout: usize): usize {
        var i: usize = 0;
        while i<self.drop_keys.len() {
            if self.drop_layouts[i]==layout && self.drop_keys[i].equals(key) { return self.drop_ids[i]; }
            i += 1;
        }
        return 0;
    }

    pub fn fail(var self, message: str) {
        if self.error.len()==0 { self.error = String.new(message); }
    }

    pub fn declares(self, text: String): bool { return contains(self.declarations.entries,text); }

    pub fn declare(var self, text: String) { self.declarations.intern(text); }

    pub fn literal(var self, text: String): String {
        let index = self.literals.intern(text);
        var out = String.new("{ ");
        descriptor(out,index,"i64",text.len());
        out.append(" }");
        return out;
    }

    fn origin(var self, source: Source, span: Span, disjoint: bool): usize {
        var file = String.new("");
        append_name(file,source.name);
        var detail = String.new("");
        if disjoint {
            detail.append(": \x60");
            if span.start<=span.end && span.end<=source.text.len() {
                var excerpt: Array<u8> = [];
                var p = span.start;
                while p<span.end {
                    excerpt.push(source.text[p]);
                    p += 1;
                }
                append_name(detail,excerpt);
            }
            detail.append("\x60 select the same array element");
        }
        let name = self.literals.intern(file);
        let suffix = self.literals.intern(detail);
        var i: usize = 0;
        while i<self.origins.len() {
            if self.origins[i].file==name && self.origins[i].detail==suffix { return i; }
            i += 1;
        }
        self.origins.push(Origin.new(name,suffix));
        self.sites.append("@clust.origin.");
        append_number(self.sites,i);
        self.sites.append(" = private unnamed_addr constant { ptr, i32, ptr, i32 } { ");
        descriptor(self.sites,name,"i32",file.len());
        self.sites.append(", ");
        descriptor(self.sites,suffix,"i32",detail.len());
        self.sites.append(" }\n");
        return i;
    }

    // Program literals precede all file paths and fault details.
    pub fn reserve_site(var self, location: Span, disjoint: bool): usize {
        let index = self.pending_sites.len();
        self.pending_sites.push(location.source_origin());
        self.disjoint.push(disjoint);
        return index;
    }

    pub fn flush_sites(var self, sources: Array<Source>) {
        while self.count<self.pending_sites.len() {
            let span = self.pending_sites[self.count].source_origin();
            let flag = self.disjoint[self.count]==true;
            self.site(sources,span,flag);
        }
    }

    fn site(var self, sources: Array<Source>, location: Span, disjoint: bool): usize {
        let span = location.source_origin();
        var reference = String.new("ptr null");
        var line: usize = 0;
        var column: usize = 0;
        if span.source<sources.len() {
            let source = sources[span.source];
            let pos = source.location(span.start);
            if pos.present {
                let key = self.origin(source,span,disjoint);
                reference = id("ptr @clust.origin.",key);
                line = pos.line;
                column = pos.column;
            }
        }
        let n = self.count;
        self.count += 1;
        self.sites.append("@clust.site.");
        append_number(self.sites,n);
        self.sites.append(" = private unnamed_addr constant { ptr, i32, i32 } { ");
        self.sites.append_string(reference);
        self.sites.append(", i32 ");
        append_number(self.sites,line);
        self.sites.append(", i32 ");
        append_number(self.sites,column);
        self.sites.append(" }\n");
        return n;
    }

    fn reporter(var self) {
        let located = self.literals.intern(String.new("%.*s:%u:%u: Clust panic%.*s\n\x00"));
        let plain = self.literals.intern(String.new("Clust panic\n\x00"));
        self.declare(String.new("declare i32 @dprintf(i32, ptr, ...)"));
        self.sites.append("define internal void @clust.report_fault() cold noinline {\n");
        self.sites.append("  %site = load ptr, ptr @clust.fault_site\n  %none = icmp eq ptr %site, null\n");
        self.sites.append("  br i1 %none, label %plain, label %lookup\nlookup:\n");
        self.sites.append("  %value = load { ptr, i32, i32 }, ptr %site\n  %origin = extractvalue { ptr, i32, i32 } %value, 0\n");
        self.sites.append("  %known = icmp ne ptr %origin, null\n  br i1 %known, label %located, label %plain\nlocated:\n");
        self.sites.append("  %line = extractvalue { ptr, i32, i32 } %value, 1\n  %col = extractvalue { ptr, i32, i32 } %value, 2\n");
        self.sites.append("  %names = load { ptr, i32, ptr, i32 }, ptr %origin\n");
        self.sites.append("  %file = extractvalue { ptr, i32, ptr, i32 } %names, 0\n  %length = extractvalue { ptr, i32, ptr, i32 } %names, 1\n");
        self.sites.append("  %detail = extractvalue { ptr, i32, ptr, i32 } %names, 2\n  %detail_length = extractvalue { ptr, i32, ptr, i32 } %names, 3\n");
        self.sites.append("  call i32 (i32, ptr, ...) @dprintf(i32 2, ptr @str.");
        append_number(self.sites,located);
        self.sites.append(", i32 %length, ptr %file, i32 %line, i32 %col, i32 %detail_length, ptr %detail)\n");
        self.sites.append("  ret void\nplain:\n  call i32 (i32, ptr, ...) @dprintf(i32 2, ptr @str.");
        append_number(self.sites,plain);
        self.sites.append(")\n  ret void\n}\n");
    }

    pub fn finish(var self): String {
        if self.error.len()!=0 { return String.new(""); }
        self.reporter();
        var out = String.new("");
        let strong = self.declares(String.new("declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1 immarg)"));
        var i: usize = 0;
        while i<self.declarations.order.len() {
            let declaration = self.declarations.entries[self.declarations.order[i]];
            if !strong || !declaration.equals(String.new("declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)")) {
                out.append_string(declaration);
                out.append("\n");
            }
            i += 1;
        }
        out.append_string(self.body);
        out.append_string(self.glue);
        out.append_string(self.sites);
        i = 0;
        while i<self.literals.order.len() {
            let key = self.literals.order[i];
            append_literal(out,key,self.literals.entries[key]);
            i += 1;
        }
        out.append_string(self.metadata);
        return out;
    }
}
