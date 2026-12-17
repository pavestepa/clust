// Application manifest reader. The supported schema has two tables,
// package and ffi. Paths are relative to the canonical manifest directory.
use core.string.String;
use crate.loader.bytes;
use crate.disk.{canonical,read_file};
use crate.diagnostic.{append_name,append_scalar};
use crate.expressions.copy_name;
use crate.ir_format.{fmt1,fmt2};

extern "C" fn frontend_directory(path: Array<u8>): i32;

pub fn directory(path: String): bool {
    unsafe* { return frontend_directory(bytes(path))!=0; }
}

pub fn join(root: String, name: String): String {
    if name.len()!=0 && name.at(0)==47 { return copy_name(name); }
    var out = copy_name(root);
    if out.len()>0 && out.at(out.len()-1)!=47 { out.append("/"); }
    out.append_string(name);
    return out;
}

fn alpha(c: u8): bool { return (c>=65 && c<=90) || (c>=97 && c<=122); }

fn valid(name: String): bool {
    if name.len()==0 || !alpha(name.at(0)) { return false; }
    var i: usize = 1;
    while i<name.len() {
        let c = name.at(i);
        if !alpha(c) && (c<48 || c>57) && c!=45 && c!=95 { return false; }
        i += 1;
    }
    return true;
}

class Reader {
    pub data: Array<u8>;
    pub pos: usize;
    pub error: String;
    new(data: Array<u8>) {
        self.data = data;
        self.pos = 0;
        self.error = String.new("");
    }

    pub fn peek(self): u8 {
        if self.pos>=self.data.len() { return 0; }
        return self.data[self.pos];
    }

    pub fn skip(var self, lines: bool) {
        while self.pos<self.data.len() {
            let c = self.peek();
            if c==32 || c==9 || c==13 || (lines && c==10) { self.pos += 1; }
            else if lines && c==35 {
                while self.pos<self.data.len() && self.peek()!=10 { self.pos += 1; }
            } else { return; }
        }
    }

    pub fn take(var self, expected: u8): bool {
        if self.peek()!=expected { return false; }
        self.pos += 1;
        return true;
    }

    pub fn quoted(var self, problem: str): String {
        var result: Array<u8> = [];
        let q = self.peek();
        if q!=34 && q!=39 { self.error = String.new(problem); return String.new(""); }
        self.pos += 1;
        while self.pos<self.data.len() {
            let c = self.peek();
            self.pos += 1;
            if c==q {
                var out = String.new("");
                append_name(out,result);
                return out;
            }
            if c==10 || c==13 || c==0 { break; }
            if q==34 && c==92 {
                let v = self.peek();
                if v==0 { break; }
                self.pos += 1;
                if v==34 || v==92 { result.push(v); }
                else if v==110 { result.push(10); }
                else if v==116 { result.push(9); }
                else if v==114 { result.push(13); }
                else if v==98 { result.push(8); }
                else if v==102 { result.push(12); }
                else if v==117 || v==85 {
                    var n: usize = if v==117 {4} else {8};
                    var code: u32 = 0;
                    while n>0 {
                        let d = self.peek();
                        if d>=48 && d<=57 { code = code*16+(d-48) as u32; }
                        else if d>=65 && d<=70 { code = code*16+(d-55) as u32; }
                        else if d>=97 && d<=102 { code = code*16+(d-87) as u32; }
                        else { break; }
                        self.pos += 1;
                        n -= 1;
                    }
                    if n!=0 || code>1114111 || (code>=55296 && code<57344) || code==0 { break; }
                    var scalar = String.new("");
                    append_scalar(scalar,code);
                    var k: usize = 0;
                    while k<scalar.len() { result.push(scalar.at(k)); k += 1; }
                } else { break; }
            } else { result.push(c); }
        }
        self.error = String.new("invalid manifest string");
        return String.new("");
    }

    pub fn key(var self): String {
        self.skip(false);
        if self.peek()==34 || self.peek()==39 { return self.quoted("expected a key"); }
        var name = String.new("");
        while self.pos<self.data.len() {
            let c = self.peek();
            if !alpha(c) && (c<48 || c>57) && c!=45 && c!=95 { break; }
            append_scalar(name,c as u32);
            self.pos += 1;
        }
        if name.len()==0 { self.error = String.new("expected a key"); }
        return name;
    }
}

pub class Project {
    pub manifest: String;
    pub root: String;
    pub entry: String;
    pub name: String;
    pub paths: Array<String>;
    new() {
        self.manifest = String.new("");
        self.root = String.new("");
        self.entry = String.new("");
        self.name = String.new("");
        let paths: Array<String> = [];
        self.paths = paths;
    }

    fn parse(var self, var reader: Reader): String {
        var section = String.new("");
        var package = false;
        var named = false;
        var entry = false;
        var ffi = false;
        var paths = false;
        var inline = false;
        var sealed_package = false;
        var sealed_ffi = false;
        self.entry = String.new("src/main.cl");
        reader.skip(true);
        while reader.pos<reader.data.len() {
            let header = !inline && reader.take(91);
            var key = reader.key();
            if reader.error.len()!=0 { return copy_name(reader.error); }
            reader.skip(false);
            if header {
                if !reader.take(93) { return String.new("invalid manifest table"); }
                section = copy_name(key);
                if section.equals(String.new("package")) {
                    if package { return String.new("duplicate package table"); }
                    package = true;
                } else if section.equals(String.new("ffi")) {
                    if ffi { return String.new("duplicate ffi table"); }
                    ffi = true;
                } else if section.equals(String.new("dependencies")) {
                    return String.new("application Cargo dependencies are retired; use extern C and FFI");
                } else { return fmt1("unsupported manifest section '~'",section); }
            } else {
                // Dotted keys are scoped to this assignment. Inline tables
                // stay open until the matching closing brace.
                var dotted = false;
                if section.len()==0 && (key.equals(String.new("package")) || key.equals(String.new("ffi"))) {
                    let is_package = key.equals(String.new("package"));
                    if (is_package && sealed_package) || (!is_package && sealed_ffi) { return String.new("duplicate manifest table"); }
                    if reader.take(46) {
                        dotted = true;
                        section = copy_name(key);
                        if is_package { package = true; } else { ffi = true; }
                        key = reader.key();
                        reader.skip(false);
                    } else {
                        if !reader.take(61) { return String.new("expected '=' in manifest"); }
                        reader.skip(false);
                        if !reader.take(123) { return String.new(if is_package {"manifest requires [package]"} else {"ffi must be a table"}); }
                        if is_package {
                            if package { return String.new("duplicate package table"); }
                            package = true;
                            sealed_package = true;
                        } else {
                            if ffi { return String.new("duplicate ffi table"); }
                            ffi = true;
                            sealed_ffi = true;
                        }
                        section = copy_name(key);
                        reader.skip(false);
                        if reader.take(125) {
                            section = String.new("");
                            reader.skip(false);
                            if reader.pos<reader.data.len() && reader.peek()!=10 && reader.peek()!=35 {
                                return String.new("unexpected manifest input");
                            }
                            reader.skip(true);
                            continue;
                        }
                        inline = true;
                        key = reader.key();
                        reader.skip(false);
                    }
                }
                if reader.error.len()!=0 { return copy_name(reader.error); }
                if !reader.take(61) { return String.new("expected '=' in manifest"); }
                reader.skip(false);
                if section.equals(String.new("package")) {
                    if key.equals(String.new("name")) {
                        if named { return String.new("duplicate package name"); }
                        named = true;
                        self.name = reader.quoted("package.name must be a string");
                    } else if key.equals(String.new("entry")) {
                        if entry { return String.new("duplicate package entry"); }
                        entry = true;
                        self.entry = reader.quoted("package.entry must be a string");
                    } else { return fmt1("unsupported package key '~'",key); }
                } else if section.equals(String.new("ffi")) {
                    if !key.equals(String.new("library_paths")) { return String.new("unsupported ffi key"); }
                    if paths { return String.new("duplicate ffi library paths"); }
                    paths = true;
                    if !reader.take(91) { return String.new("ffi.library_paths must be an array"); }
                    reader.skip(true);
                    while !reader.take(93) {
                        let path = reader.quoted("ffi.library_paths entries must be strings");
                        if reader.error.len()!=0 { return copy_name(reader.error); }
                        self.paths.push(path);
                        reader.skip(true);
                        if reader.take(93) { break; }
                        if !reader.take(44) { return String.new("expected ',' in library paths"); }
                        reader.skip(true);
                    }
                } else if key.equals(String.new("dependencies")) {
                    return String.new("application Cargo dependencies are retired; use extern C and FFI");
                } else if key.equals(String.new("ffi")) { return String.new("ffi must be a table"); }
                else if key.equals(String.new("package")) { return String.new("manifest requires [package]"); }
                else { return fmt1("unsupported manifest section '~'",key); }
                if dotted { section = String.new(""); }
                if inline {
                    if reader.error.len()!=0 { return copy_name(reader.error); }
                    reader.skip(false);
                    if reader.take(44) { reader.skip(false); continue; }
                    if !reader.take(125) { return String.new("expected '}' in manifest"); }
                    inline = false;
                    section = String.new("");
                }
            }
            if reader.error.len()!=0 { return copy_name(reader.error); }
            reader.skip(false);
            if reader.pos<reader.data.len() && reader.peek()!=10 && reader.peek()!=35 {
                return String.new("unexpected manifest input");
            }
            reader.skip(true);
        }
        if inline { return String.new("unterminated inline table"); }
        if !package { return String.new("manifest requires [package]"); }
        if !named { return String.new("package.name must be a string"); }
        if !valid(self.name) { return String.new("package.name must start with an ASCII letter and contain only letters, digits, '-' or '_'"); }
        return String.new("");
    }

    pub fn resolve(var self, path: String): String {
        var file = copy_name(path);
        if directory(path) { file = join(path,String.new("Clust.toml")); }
        else {
            var start = path.len();
            while start>0 && path.at(start-1)!=47 { start -= 1; }
            var i: usize = 0;
            while i<10 && start+i<path.len() && path.at(start+i)==str_byte_at("Clust.toml",i) { i += 1; }
            if i!=10 || start+i!=path.len() {
                self.entry = copy_name(path);
                return String.new("");
            }
        }
        var errors: Array<String> = [];
        self.manifest = canonical(file,errors);
        if errors.len()!=0 { return fmt2("~: ~",file,errors[0]); }
        self.root = crate.profile.parent(self.manifest);
        let text = read_file(self.manifest,errors);
        if errors.len()!=0 { return fmt2("~: ~",self.manifest,errors[0]); }
        var reader = Reader.new(text);
        let problem = self.parse(reader);
        if problem.len()!=0 { return problem; }
        var i: usize = 0;
        while i<self.paths.len() {
            let resolved = canonical(join(self.root,self.paths[i]),errors);
            if errors.len()!=0 { return fmt1("FFI library directory: ~",errors[0]); }
            if !directory(resolved) { return String.new("ffi.library_paths entries must be directories"); }
            self.paths[i] = resolved;
            i += 1;
        }
        let absolute = canonical(join(self.root,self.entry),errors);
        if errors.len()!=0 { return fmt1("package entry: ~",errors[0]); }
        let n = absolute.len();
        if n<4 || absolute.at(n-4)==47 || absolute.at(n-3)!=46 || absolute.at(n-2)!=99 || absolute.at(n-1)!=108 {
            return String.new("package entry must be a .cl file");
        }
        self.entry = absolute;
        return String.new("");
    }
}
