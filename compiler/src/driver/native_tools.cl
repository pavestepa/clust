// File-mode native builds consume the same completed module as emit-llvm.
use core.string.String;
use crate.loader.bytes;
use crate.disk.{arg,argc,canonical,regular};
use crate.diagnostic.append_name;
use crate.source.Source;
use crate.ir_module.Module;

extern "C" fn frontend_artifact(ir: Array<u8>, output: Array<u8>, options: Array<u8>, archive: i32, run_from: i32): i32;
extern "C" fn frontend_mkdirs(path: Array<u8>): i32;
extern "C" fn frontend_copy(source: Array<u8>, dest: Array<u8>): i32;
extern "C" fn frontend_execute(path: Array<u8>, first: i32): i32;

extern "C" fn frontend_runtime_mode(): i32;
extern "C" fn frontend_runtime(var data: Array<u8>): i64;
extern "C" fn frontend_darwin(): i32;
extern "C" fn frontend_arm64(): i32;

extern "C" fn frontend_puro(): i32;
extern "C" fn frontend_explain(): i32;

pub fn puro_mode(): u8 {
    unsafe* { return frontend_puro() as u8; }
}

pub fn explain(): bool {
    unsafe* { return frontend_explain()!=0; }
}

pub fn darwin(): bool {
    unsafe* { return frontend_darwin()!=0; }
}

pub fn arm64(): bool {
    unsafe* { return frontend_arm64()!=0; }
}

pub fn runtime_mode(): i32 {
    unsafe* { return frontend_runtime_mode(); }
}

pub fn runtime_path(native_io: bool): String {
    var data: Array<u8> = [];
    var n: i64 = 0;
    unsafe* { n = frontend_runtime(data); }
    if n<0 {
        var path = crate.profile.parent(arg(0));
        if path.len()!=0 { path.append("/"); }
        if native_io { path.append("libclust_native_runtime.a"); }
        else { path.append("libclust_runtime.a"); }
        return path;
    }
    data.reserve(n as usize);
    while data.len()<n as usize { data.push(0); }
    unsafe* { if frontend_runtime(data)!=n { return String.new(""); } }
    var path = String.new("");
    append_name(path,data);
    return path;
}

pub class Options {
    pub project: crate.manifest.Project;
    pub run: bool;
    pub first: i32;
    pub request: String;
    pub build: bool;
    pub release: bool;
    pub checked: bool;
    pub kind: u8;
    pub path: String;
    new(build: bool) {
        self.project = crate.manifest.Project.new();
        self.run = false;
        self.first = argc();
        self.request = String.new("");
        self.build = build;
        self.release = false;
        self.checked = true;
        self.kind = 0;
        self.path = String.new("");
    }

    pub fn parse(var self): String {
        let implicit = argc()<3 || crate.ir_text.starts(arg(2),"-");
        let input = if implicit {String.new(".")} else {arg(2)};
        var i: i32 = if implicit {2} else {3};
        var explicit = false;
        while i<argc() {
            let option = arg(i);
            if option.equals(String.new("--overflow-checks=off")) { self.checked = false; }
            else if option.equals(String.new("--overflow-checks=on")) { self.checked = true; }
            else if option.equals(String.new("--release")) { self.release = true; }
            else if self.run && option.equals(String.new("--")) {
                self.first = i+1;
                break;
            } else if crate.ir_text.starts(option,"--package-name=") {
                if option.len()==15 { return String.new("package name cannot be empty"); }
            }
            else if self.build && !self.run && option.equals(String.new("--emit=object")) { self.kind = 1; }
            else if self.build && !self.run && option.equals(String.new("--emit=staticlib")) { self.kind = 2; }
            else if self.build && !self.run && option.equals(String.new("-o")) {
                i += 1;
                if i>=argc() { return String.new("-o requires a path"); }
                self.path = arg(i);
                explicit = true;
            } else {
                var message = String.new("unknown option '");
                message.append_string(option);
                message.append("'");
                return message;
            }
            i += 1;
        }
        let problem = self.project.resolve(input);
        if problem.len()!=0 { return problem; }
        if self.build && self.project.manifest.len()!=0 {
            self.request = crate.expressions.copy_name(self.path);
            self.path = self.artifacts();
            self.path.append("/");
            if self.kind==2 { self.path.append("lib"); }
            self.path.append_string(self.project.name);
            if self.kind==1 { self.path.append(".o"); }
            if self.kind==2 { self.path.append(".a"); }
        } else if self.build && !explicit {
            var path = bytes(input);
            var pos = path.len();
            while pos>0 && path[pos-1]!=47 && path[pos-1]!=46 { pos -= 1; }
            if pos>1 && path[pos-1]==46 && path[pos-2]!=47 {
                while path.len()>=pos { path.pop(); }
            }
            append_name(self.path,path);
            if self.kind==1 { self.path.append(".o"); }
            if self.kind==2 { self.path.append(".a"); }
        }
        return String.new("");
    }

    pub fn protect(self, sources: Array<Source>): bool {
        if !self.safe(self.path,sources) { return false; }
        return self.request.len()==0 || self.safe(self.request,sources);
    }

    fn safe(self, output: String, sources: Array<Source>): bool {
        if output.equals(self.project.entry) || output.equals(self.project.manifest) { return false; }
        if !regular(output) { return true; }
        var errors: Array<String> = [];
        let resolved = canonical(output,errors);
        if errors.len()!=0 || resolved.equals(self.project.manifest) { return false; }
        var i: usize = 0;
        while i<sources.len() {
            var path = String.new("");
            append_name(path,sources[i].name);
            if path.equals(resolved) { return false; }
            i += 1;
        }
        return true;
    }

    fn artifacts(self): String {
        let subdir = if self.release {String.new("target/clust/artifacts/release")} else {String.new("target/clust/artifacts/debug")};
        return crate.manifest.join(self.project.root,subdir);
    }

    pub fn message_path(self): String {
        if self.request.len()!=0 { return crate.expressions.copy_name(self.request); }
        return crate.expressions.copy_name(self.path);
    }

    pub fn produce(self, data: Array<u8>, m: Module, runtime: String, var error: String): i32 {
        let project = self.project.manifest.len()!=0;
        if project {
            let directory = bytes(self.artifacts());
            unsafe* {
                if frontend_mkdirs(directory)!=0 { error.append_string(crate.disk.error()); return 1; }
            }
        }
        var args = String.new("-x\x00ir\x00");
        if self.release { args.append("-O3\x00"); }
        else { args.append("-Og\x00"); }
        if self.kind!=0 { args.append("-c\x00"); }
        args.append("-\x00");
        if self.kind==0 {
            var j: usize = 0;
            while j<self.project.paths.len() {
                args.append("-L\x00");
                args.append_string(self.project.paths[j]);
                args.append("\x00");
                j += 1;
            }
            if m.runtime {
                args.append("-x\x00none\x00");
                args.append_string(runtime);
                args.append("\x00-lpthread\x00-ldl\x00-lm\x00");
                unsafe* { if frontend_darwin()!=0 { args.append("-liconv\x00"); } }
            }
            var i: usize = 0;
            while i<m.libraries.len() {
                args.append("-l");
                args.append_string(m.libraries[i]);
                args.append("\x00");
                i += 1;
            }
        }
        let options = bytes(args);
        let path = bytes(self.path);
        let archive: i32 = if self.kind==2 {1} else {0};
        let first: i32 = if self.run && !project {self.first} else {0};
        unsafe* {
            let status = frontend_artifact(data,path,options,archive,first);
            if status!=0 || !project { return status; }
            if self.run { return frontend_execute(path,self.first); }
            if self.request.len()!=0 && !self.request.equals(self.path) {
                let dest = bytes(self.request);
                if frontend_copy(path,dest)!=0 {
                    error.append_string(self.request);
                    error.append(": ");
                    error.append_string(crate.disk.error());
                    return 1;
                }
            }
        }
        return 0;
    }
}
