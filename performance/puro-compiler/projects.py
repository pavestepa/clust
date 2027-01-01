"""Ordered file overlays for the differential package loader."""
import struct
from pathlib import Path


def project(files):
    out = bytearray(b"PJ01" + struct.pack("<Q", len(files)))
    for path, body in files.items():
        for value in (path, body):
            raw = value.encode() if isinstance(value, str) else value
            out.extend(struct.pack("<Q", len(raw)))
            out.extend(raw)
    return bytes(out)


def cases(reference):
    for text in [
        "fn g(xs:Array<i32>){} fn f(){g([1,2]);}",
        "fn f(): Array<i32> {return [3,4];}",
        "fn f(): Array<i32> {let xs = [1]; return xs;}",
        "fn f(){var xs = []; var ys = xs.copy(); ys.push(7);}",
        "fn f(){let xs:Array<Array<i32>> = [[1],[2,3]];}",
        "fn f(){let xs = [false]; var ys = xs; ys.reserve(20);}",
        "fn f(){let xs = [1]; { let xs = [2]; } }",
        "fn f(){let xs = [1]; if true {var xs = [2]; xs.push(3);} }",
        "fn f(){let xs = [1]; let f = (xs:i32) => i32 {return xs;};}",
        "mod z{pub fn f(){} pub fn g(){}} use z.{f,g}; fn main(){f();g();}",
        "mod a {pub fn f(){}} mod b {pub fn f(){}} use a.*; use b.*; use a.f; fn main(){f();}",
        "mod a{pub enum E {X}} fn f(x:a.E){match x {a.E.X => 1};}",
        "mod a {pub struct T{new(){}}} use a.T as A; fn f<T>(x:T):A{return A.new();}",
        "mod a {pub mod b {pub fn x(){}}} mod b {use super.a.b.x; fn f(){x();}}",
        "mod a{pub fn f(){}} mod b{pub use super.a.f;} mod c{pub use super.a.f;} use b.*; use c.*; fn main(){f();}",
        "mod a {pub(super) fn f(){}} mod b {pub use super.a.f;}",
        "mod a{fn x(){}} mod b{use super.a.*; use self.x;}",
        "mod a{pub fn x(){}} mod b{use super.a.x; pub fn y(){x();}}",
        "mod a { pub(in crate.a) fn f(){} } use a.f;",
        "mod a {pub fn f(){}} mod b {pub use super.a.f;} use b.f as h; fn main(){h();}",
        "mod a {mod b {pub fn f(){}}} fn main(){a.b.f();}",
        "mod a {pub fn f(){}} use a.f; fn main(){let f = f; f();}",
        "mod a {pub mod b {pub fn f(){}}} use a.{b as c}; fn main(){c.f();}",
        "mod a {pub fn f(){}} use a.f; fn g(){let x=match 1 {f=>f};}",
        "mod a {pub fn f(){}} mod z {pub use super.a.*;} use z.f;",
        "mod core {pub mod intrinsic {pub fn f(){}}} fn main(){core.intrinsic.f();}",
        "mod a {pub fn x(){}} mod b {pub fn x(){}} use a.x as f; use b.x as f;",
        "mod a {pub fn f(){}} mod b {use super.a.f; pub use self.f as g;}",
        "mod a {pub fn f(){}} mod b {use super.a.f; pub(super) use self.f as g;}",
        "use core.char.from_u32; fn main(){from_u32(10);}",
        "use core.storage.*;", "use core.intrinsic.*;", "use core.weak.Weak;",
        "", "mod a;", "mod main;", "mod a {} mod a {}", "mod a {mod missing;} mod b;",
        "mod a {pub(in crate.b) fn bad(){}} pub(super) mod z {}",
        '#[rust("lib.f")] extern "Rust" fn foo();',
        "fn main() {}", "fn f(){} fn f(){}", "mod a {} fn a(){}",
        "mod a {pub fn f(){}} use a.f; fn main(){f();}",
        "mod a {fn f(){}} use a.f;", "mod a {fn f(){}} fn main(){a.f();}",
        "mod a {pub fn f(){}} use a.f.*;", "use super.f;", "use wrong.path;",
        "mod a {} use a.b;", "fn a(){} use a.b;", "mod a{pub mod b{pub fn f(){}}} use a.b as c; use c.f;",
        "mod a {pub fn f(){}} use a.{self as alias,f as x}; fn main(){alias.f(); x();}",
        "mod a {pub fn f(){} pub fn g(){}} use a.f as x; use a.g as x;",
        "mod a {pub(crate) fn f(){}} pub use a.f;",
        "mod a {pub(super) fn f(){}} pub(crate) use a.f;",
        "mod a {pub mod b{pub(super) fn f(){}}} use a.b.f;",
        "mod a {pub mod b{pub(in crate.a) fn f(){}} use b.f;}",
        "mod a {pub use super.b.z;} mod b {pub use super.c.z;} mod c {pub fn z(){}} use a.z;",
        "mod a {pub use super.b.z;} mod b {pub use super.a.z;}",
        "mod a {pub use super.b.*; pub fn x(){}} mod b {pub use super.a.*; pub fn y(){}} use a.y; use b.x;",
        "mod a {pub fn f(){}} mod b {pub fn f(){}} use a.*; use b.*;",
        "mod a {pub fn f(){}} mod b {pub fn f(){}} use a.*; use b.*; fn main(){f();}",
        "mod a {pub fn f(){}} mod b {pub fn f(){}} use a.*; use b.*; use b.f; fn main(){f();}",
        "mod a {pub fn f(){}} mod b {pub fn f(){}} mod c {pub use super.a.*; pub use super.b.*;} use c.f;",
        "mod a {pub fn f(){}} use a.*; fn f(){} fn main(){f();}",
        "mod a {pub fn f(){}} use a.f; use a.f; fn main(){f();}",
        "mod a {} mod b {pub fn a(){}} use b.a; fn main(){a();}",
        "mod core {pub mod option {pub fn f(){}}} use core.option.f; fn main(){f();}",
        "mod z{pub fn f(){}} mod a{pub fn f(){}} fn main(){z.f(); a.f();}",
        "fn f(x:i32):i32{return x;} fn g(f:i32):i32{return f;}",
        "enum E { X(i32), Y } fn f(e:E):i32{return match e { E.X(v)=>v,E.Y=>0 };}",
        "use core.option.Option; fn f():Option<i32>{return Option.Some(1);}",
        "use core.result.*;", "use core.unknown;", "use core.math.*;",
        "use core.string.String;", "use core.fs.*;", "use core.net.*;", "use core.*;",
        "fn main(){var x:Array<i32>=[1,2]; x.push(3);}", "fn f(){var x=[1]; x.push(2);}",
        'extern "C" {fn x(); fn y();} fn f(){unsafe*{x();}}',
    ]:
        yield project({"main.cl": text})
    for main, files in [
        ("mod x;", {"x.cl": "", "x/mod.cl": ""}),
        ("mod a;", {"a.cl": "mod b;", "a/b.cl": "mod c;", "a/b/c/mod.cl": "fn f(){}"}),
        ("mod a {mod b;}", {"a/b.cl": "fn bad( {"}),
        ("mod z; mod a;", {"a.cl": "fn a(){}", "z/mod.cl": "pub fn z(){}"}),
        ("mod m; use m.x; fn main(){x();}", {"m.cl": "pub fn x(){}"}),
        ("mod x; mod y;", {"x.cl": "fn (){}", "y.cl": "fn (){}"}),
        ("mod a;", {"a.cl": "mod b;", "a/b.cl": "use super.super.a.b;"}),
    ]:
        yield project({"main.cl": main, **files})
    for path in sorted((reference / "examples").rglob("main.cl")):
        files = {str(f.relative_to(path.parent)): f.read_bytes()
                 for f in sorted(path.parent.rglob("*.cl")) if f != path}
        yield project({"main.cl": path.read_bytes(), **files})
    for path in sorted((reference / "performance").rglob("*.cl")):
        yield project({"main.cl": path.read_bytes()})
    for depth in (31, 32, 33):
        files = {"main.cl": "mod child;"}
        for level in range(depth):
            files["child/" * level + "child.cl"] = "mod child;" if level+1 < depth else "pub fn f(){}"
        yield project(files)
    from native import snippets
    for text in snippets():
        yield project({"main.cl": text})
    port = Path(__file__).parent / "clust"
    for entry in ("main.cl", "driver.cl"):
        yield project({entry: (port / entry).read_bytes(),
                       **{f.name: f.read_bytes() for f in sorted(port.glob("*.cl")) if f.name != entry}})


def invalid():
    for path in ("", ".", "..", "a/b.cl", "/abs.cl", "a\0b.cl"):
        yield project({path: ""})
    for path in ("a//b.cl", "./a.cl", "a/../b.cl", "a/."):
        yield project({"main.cl": "", path: ""})
    one = project({"main.cl": "mod foo;"})
    yield one[:-1]
    yield one + b"x"
    yield one[:4] + struct.pack("<Q", 2) + one[12:] * 2
    yield project({"bad.cl": b"\xff"})
    yield project({})


def construction_cases():
    # Keep this pass isolated until closure preparation and inheritance run
    # in the production order. Validate exact error spans as well as messages.
    base = "class Base {new(){}} class Derived:Base {value:i32;new(flag:bool){"
    for body in [
        "", "super.new();self.value=1;", "super.new();super.new();",
        "self.value=1;super.new();", "let alias=self;super.new();",
        "value=1;super.new();", "let value=2;let n=value;super.new();self.value=n;",
        "let (value,b)=(1,2); let n=value;super.new();", "super.new(self.value);",
        "super.new(if flag {super.new();} else {super.new();});",
        "while flag {super.new();}", "loop {super.new();break;}",
        "if flag {super.new();}", "if flag {super.new();} super.new();",
        "if flag {super.new();} else {super.new();} self.value=1;",
        "if flag {super.new();} self.value=1;",
        "match flag {true=>{super.new();},false=>{super.new();}}; self.value=1;",
        "match flag {true=>{super.new();},false=>{}}; self.value=1;",
        "match flag {v if super.new()=>1,_=>0};", "flag && super.new();",
        "flag || super.new();super.new();", "unsafe* {super.new();}",
        "let f=() => i32 {return 1;};super.new();", "super.new();return;",
    ]:
        yield b"PK" + project({"main.cl": base + body + "}}"})[2:]
    for text in ["class Root {new(){super.new();}}",
                 "class A {new(){} drop(){super.new();}}",
                 "class A {new(){} pub reset(var self){super.new();}}",
                 "mod a {pub class Base {new(){}}} use a.Base; class B:Base {new(){super.new();}}"]:
        yield b"PK" + project({"main.cl": text})[2:]


def closure_cases(reference):
    for text in [
        "fn f(){let x=2;return ()=>i32{let z=()=>i32{return x;};return z();};}",
        "class C<T> {value:T;new(x:T){self.value=x;}pub f(self){return ()=>T{return self.value;};}}",
        "fn f(){var x=2;let read=()=>i32{return x;};x+=2;return read();}",
        "fn f(){var x=2;let f=()=>i32{let x=3;return x;};return f()+x;}",
        "fn f(){let x=2;var x;let f=()=>i32{x+=2;return x;};return f();}",
        "fn f(){let x=1;return ()=>i32{let f=()=>i32{return x;};return f();};}",
        "fn f(){let x=2;let y=1;return ()=>i32{return y+x;};}",
        "fn f(){var x=2;var y=1;let f=()=>i32{y+=x;return y;};return f()+x;}",
        "fn f<T>(var x:T){let f=()=>T{return x;};let y=f();return x;}",
        "fn f<T>(x:T){let f:(T)=>T=(y:T)=>T{return x;};return f(x);}",
        "fn f(){let n=2;return (x:i32)=>i32{return x+n;};}",
        "fn f(){let n=2;let f=()=>i32{return n;};return ()=>i32{return f();};}",
        "fn f(){let a=1;return ()=>i32{let x=a;return match x {a=>a};};}",
        "fn f(){let b=true;return ()=>bool{return !b;};}",
        "fn f(){let x=1;return ()=>i32{let x=x+2;return x;};}",
        "fn f(){let v=3;return ()=>i32{return if true {v} else {1};};}",
        "interface I{fn call(self,x:i32):i32;} fn f():I{let b=2;return (a:i32)=>i32{return a+b;};}",
        "fn f(x:i32){let g=()=>i32{return x;};let h=()=>i32{return x+1;};return g()+h();}",
        "fn f(){var n=2;let f=()=>i32{n+=1;return n;};let g=()=>i32{return f();};return g();}",
        "fn f(){let x=2;return ()=>i32{let x=3;return x;};}",
        "fn f(){let x=1;let g=()=>i32{let a=2;return a+x;};return g();}",
        "fn f(){let f=() => i32 {return 1;};return f();}",
        "fn f<T>(x:T){let f=(y:T)=>T{return y;};return f(x);}",
        "fn f(){let x=2;return () => i32 {return x;};}",
        "fn f(x:i32){let y=2;let f=(z:i32)=>i32{return y+x+z;};return f(3);}",
        "fn f(x:i32){let f=(x:i32)=>i32{return x;};return f(x);}",
        "fn f(){var x=2;let f=()=>i32{x+=1;return x;};return f();}",
        "fn f(){var x=2;let f=()=>i32{return x;};return f()+x;}",
        "fn f(){var x=2;let f=()=>i32{x+=1;return x;};return f;}",
        "fn f(){let x=2;let f=()=>i32{x+=1;return x;};return f();}",
        "fn f(){let x=2;let f:()=>i32=()=>i32{return x;};return f();}",
        "fn f(){let x=2;let f:()=>u32=()=>i32{return x;};return f();}",
        "fn f(){let x=2;let f=()=>i32{let x=3;return x;};return f();}",
        "fn f(){let x=2;let f=()=>i32{if true {let x=3;return x;}return x;};return f();}",
        "fn f(){let x=2;let f=()=>i32{return match x {a=>a};};return f();}",
        "fn f(){let (x,y)=(1,2);let f=()=>i32{return x;};return f();}",
        "fn f(){var x=2;let f=()=>i32{x+=1;return x;};var f;}",
        "fn f(){var x=2;let f=()=>i32{x+=1;return x;};return f<i32>();}",
        "fn f(){var x=2;return var ()=>i32{x+=1;return x;};}",
        "fn f(x:i32){return var ()=>i32{x+=1;return x;};}",
        "fn f(){let x=2;return ()=>i32{let y=3;let z=()=>i32{return y;};return z()+x;};}",
        "class C {x:i32; new(){self.x=2;} pub f(self){return ()=>i32{return self.x;};}}",
        "class C {new(){} pub f(self){return ()=>i32{return 1;};}}",
        "fn add(var x:i32){x+=1;} fn f(){var x=2;let f=()=>i32{add(x);return x;};return f();}",
        "class C {new(){} pub inc(var self){}} fn f(){var c=C.new();let f=()=>i32{c.inc();return 1;};return f();}",
        "fn f<T>(x:T){let f=()=>T{return x;};return f();}",
        "fn f(){let f=()=>i32{return 2;};let g=()=>i32{return f();};return g();}",
        "fn f(){let x=2;let f=()=>i32{return x;};let g=()=>i32{return f();};return g();}",
    ]:
        yield b"PL" + project({"main.cl": text})[2:]
    for path in sorted((reference / "examples").rglob("main.cl")):
        files = {str(f.relative_to(path.parent)): f.read_bytes()
                 for f in sorted(path.parent.rglob("*.cl")) if f != path}
        yield b"PL" + project({"main.cl": path.read_bytes(), **files})[2:]
    from native import snippets
    for text in snippets():
        if "=>" in text:
            yield b"PL" + project({"main.cl": text})[2:]


def application_cases(reference):
    # Exercise strict application syntax even for translated historical tests.
    import json
    import re
    tests = reference / "compiler/core/src/check/inheritance/tests.rs"
    seen = set()
    for token in re.findall(r'"(?:[^"\\\n]|\\.)*"', tests.read_text()):
        text = json.loads(token)
        if "class " in text or "interface " in text:
            seen.add(text.replace("->", ":"))
    for text in sorted(seen):
        yield b"PH" + project({"main.cl": text})[2:]
    for text in [
        "class A:B {new(){}} class B:A {new(){}}",
        "class A:Missing {new(){super.new();super.new();}}",
        "class A:Missing {new(){let y=1;let f=()=>i32{y+=1;return y;};}}",
        "class A {new(){}} class B:A {new(){}}",
        "class A {new(){}} class B:A {new(){super.new();}}",
        "class A {new(){}} class B:A {new(){let f=()=>i32{return 1;};super.new();}}",
        "class A {new(){}} struct B:A {new(){}}",
        "struct A {new(){}} class B:A {new(){}}",
        "enum A {X} class B:A {new(){}}",
        "class A:(i32,i32){new(){}}",
        "class A {new(){} pub read():i32{return 1;}} class B:A{new(){super.new();}pub read(self):i32{return 1;}}",
        "class A {new(){} pub read(self):i32{return 1;}} class B:A{new(){super.new();}pub read(self):async i32{return 1;}}",
        "class A{new(){} const x:i32=1;pub x:i32;}",
        "class A<T> {new(){} pub f(self,x:T):T{return x;}} class B<U>:A<U>{new(){super.new();}} class C:B<i32>{new(){super.new();}pub f(self,x:i32):i32{return x;}}",
        "const N:usize=M*2;const M:usize=2;class A<const K:usize=N>{new(){} pub f(self,x:{i32;K}){}} class B:A{new(){super.new();}pub f(self,x:{i32;4}){}}",
        "const X:i32=X;",
        "const X:i32=Y;const Y:i32=X;",
        "const X:i32=unknown;",
        "const N:i32=if true {1} else {M};",
        "const N:i32=if true {let x=2;x} else {1};",
        "const X:i32=f();fn f():i32{return 3;}",
        "const X:i32=1/0;",
        "const X:i32=1<<32;",
        "const X:u8=255+1;",
        "const X:i8=-128;",
        "const X:u128=340282366920938463463374607431768211456;",
        "const X:i32=1u64;",
        "const X:u32=0xff_00;const Y:u32=X+1;",
    ]:
        yield b"PH" + project({"main.cl": text})[2:]
    for n in (31, 32, 33):
        classes = "".join(f"class C{i:02}:C{i+1:02}{{new(){{super.new();}}}}" for i in range(n-1))
        constants = "".join(f"const N{i:02}:usize=N{i+1:02}+1;" for i in range(n-1))
        yield b"PH" + project({"main.cl": classes + f"class C{n-1:02}{{new(){{}}}}"})[2:]
        yield b"PH" + project({"main.cl": constants + f"const N{n-1:02}:usize=1;"})[2:]
    for data in construction_cases():
        yield b"PH" + data[2:]
    for data in closure_cases(reference):
        yield b"PH" + data[2:]
    for data in cases(reference):
        yield b"PH" + data[2:]


def inner_cases(reference):
    for text in [
        'extern "C" fn get():i32;',
        'extern "C" {fn a();fn b(x:u64):bool;}',
        'extern "C" fn fill(var data:Array<u8>):usize;',
        'extern "C" fn bad(var n:i32);',
        'extern "C" fn x(s:str);',
        'extern "C" fn x():char;',
        'extern "C" fn x():u128;',
        'extern "C" fn x(y:()):i32;',
        'extern "C" fn x(y:bool):f64;',
        'extern "C" fn main():i32;',
        'pub extern "C" fn x(y:i32):i32{return y;}',
        '#[link("m")] extern "C" fn cos(x:f64):f64;',
        '#[safety("requires a checked handle")] extern "C" fn close(fd:i32):i32;',
        '#[link("m")] pub extern "C" fn f(){}',
        'mod a {pub extern "C" fn get():i32;}',
        'extern "C" fn x(v:Array<u16>);',
        'extern "C" fn x(v:i8):u8;',
    ]:
        yield b"PT" + project({"main.cl": text})[2:]
    for text in [
        "fn f(a:I):I{return a;}",
        "fn f(a:I,b:I):I{return a;}",
        "fn f(a:I,b:I):I{let c=b;return c;}",
        "fn f(a:I,b:bool):I{return if b{a}else{a};}",
        "fn f(a:I,b:I,c:bool):I{return if c{a}else{b};}",
        "fn f(a:I,n:i32):I{return if n==0{a}else{f(a,n-1)};}",
        "fn f(a:I):I{return g(a);} fn g(x:I):I{return h(x);} fn h(y:I):I{return y;}",
        "fn f(a:I):I{let g=a;return g(a);} fn g(x:I):I{return x;}",
        "fn f(a:I):I{var b=a;return b;}",
        "fn f(a:I):I{let b:I=a;return b;}",
        "fn f<I>(a:I):I{return a;}",
        "fn f(x:(I,I),cb:(I)=>I):I{return cb(x.0);}",
        "fn f(a:I):I{return g(a,h());} fn g(x:I,y:i32):I{return x;}",
        "interface J {read(self,x:I):I;}",
        "struct A {f:I;new(x:I){self.f=x;}pub get(self,y:I):I{return self.f;}}",
        "class A<I> {new(){}pub f(self,x:I):I{return x;}}",
        "enum E {A(I),B{f:I}}",
        "class A{new(){} pub read(self,x:I):I{return x;}} class B:A{new(){super.new();}pub read(self,y:I):I{return y;}}",
    ]:
        yield b"PT" + project({"main.cl": "interface I{call(self):i32;} " + text})[2:]
    for text in [
        "interface I<T>{get(self):T;} fn f(x:I<i32>):I<i32>{return x;}",
        "mod a {pub interface I{get(self):i32;}} use a.I; fn f(x:I):I{return x;}",
        "interface I{p(self):i32;} fn f(x:I){let h=()=>I{return x;};return h();}",
    ]:
        yield b"PT" + project({"main.cl": text})[2:]
    for data in application_cases(reference):
        yield b"PT" + data[2:]

def default_cases(reference):
    for text in [
        "interface I {f(self):i32{return 1;}}",
        "interface I {f(self):i32{return 1;}} class A:I {new(){}}",
        "interface I {f(self):i32{return 1;}} class A:I {new(){}pub f(self):i32{return 2;}}",
        "interface I {f(self):i32{return 1;}} interface J {f(self):i32{return 2;}} class A:I,J{new(){}}",
        "interface I {f(self):i32{return 1;}} interface J {f(self):i32{return 2;}} class A:I,J{new(){}pub f(self):i32{return 3;}}",
        "interface I<T> {id(self,x:T):T{return x;}} class A:I<i32>{new(){}}",
        "interface I<T=i32> {id(self,x:T):T{return x;}} struct A:I{new(){}}",
        "interface I<T> {id(self,x:T):T{return x;}} class A:I{new(){}}",
        "interface I<T> {id(self,x:T):T{return x;}} class A:I<i32,bool>{new(){}}",
        "interface I<T> {id<U>(self,x:(T,U)):U{return x.1;}} class A<U>:I<U>{new(){}}",
        "interface I {id<T:Copy>(self,x:T):T{return x;}} class A:I {new(){}}",
        "interface I {f(self):i32{return 1;}} class A:I,I {new(){}}",
        "interface I {f(self):i32{return 1;}} class A:I {new(){}} class B:A{new(){super.new();}}",
        "interface I {z(self){self.a();} a(self){} b(self);c(){}} class A:I{new(){}}",
        "interface I {read(self):i32; value(self):i32{return self.read();}} class A:I{new(){}}",
        "interface I<const N:usize> {len(self):usize{return N;}} class A:I<3>{new(){}}",
        "interface I<const N:usize> {len(self):usize{let N=N;return N;}} class A:I<3>{new(){}}",
        "interface I<const N:usize> {len(self,N:usize):usize{return N;}} class A:I<3>{new(){}}",
        "interface I<const N:usize> {len(self):usize{return match 3 {N=>N};}} class A:I<3>{new(){}}",
        "interface I<const N:usize> {len<const M:usize>(self,x:{u8;M}):usize{return M+N;}} class A:I<3>{new(){}}",
        "interface B{b(var self){}} interface A{a(self){}} class C:B,A{new(){}}",
        "mod a {pub interface I<T> {f(self,x:T):T{return x;}}} use a.I; class C:I<u32>{new(){}}",
        "interface I{read(self):i32{return 0;}} class C:I{new(){}drop(){}}",
    ]:
        yield b"PD" + project({"main.cl":text})[2:]
    for data in inner_cases(reference):
        if b"interface " in data or b"core." in data or b"extern " in data:
            yield b"PD" + data[2:]


def base_cases(reference):
    for text in [
        "class A{new(){}} class B:A{new(){super.new();}}",
        "class A{v:i32;new(n:i32){self.v=n;}pub get(self):i32{return self.v;}} class B:A{new(){super.new(2);}}",
        "class A{new(){} pub read(self):i32{return 1;}} class B:A{new(){super.new();}pub read(self):i32{return super.read()+2;}}",
        "class A{new(){} read(self):i32{return 1;}} class B:A{new(){super.new();}pub read(self):i32{return super.read();}}",
        "class A{new(){} pub hi(self){super.missing();}} class B:A{new(){super.new();}}",
        "class A{new(){}pub f(self,x:i32):i32{return x;}pub a(self){} hidden(self){}} class B:A{new(){super.new();}} class C:B{new(){super.new();}pub g(self):i32{return super.f(2);}}",
        "class A{new(){}pub f(self,x:i32):i32{return x;}} class B:A{new(){super.new();}pub f(self,y:i32):i32{return super.f(y);}} class C:B{new(){super.new();}}",
        "class A<T>{new(){} pub f(self,x:T):T{return x;}} class B<U>:A<U>{new(){super.new();}}",
        "class A<T>{new(){} pub f<V>(self,x:T,y:V):T{return x;}} class B<U>:A<U>{new(){super.new();}pub g(self,x:U):U{return super.f<i32>(x,3);}}",
        "class A<T>{new(){}} class B:A<i32>{new(){super.new();}}",
        "class A<T,U>{new(){}} class B<T,U>:A<U,T>{new(){super.new();}}",
        "class A<const N:usize>{new(){} pub size(self):usize{return N;}} class B<const M:usize>:A<M>{new(){super.new();}}",
        "interface I{read(self):i32;}class A:I{new(){}pub read(self):i32{return 3;}}class B:A{new(){super.new();}}",
        "interface I<T>{read(self):T;}class A<T>:I<T>{new(){}} class B<U>:A<U>{new(){super.new();}}",
        "class A{new(){}pub run(var self,var x:i32){x+=1;}}class B:A{new(){super.new();}drop(){}}",
        "class A{new(){}pub run(x:i32):i32{return x;}}class B:A{new(){super.new();}}",
        "class A{new(){}pub run(self):i32{return 2;}}class B:A{new(flag:bool){if flag{super.new();}else{super.new();}}pub f(self){let x=super.run();}}",
    ]:
        yield b"PB" + project({"main.cl":text})[2:]
    for data in default_cases(reference):
        yield b"PB" + data[2:]
    for data in inner_cases(reference):
        if b"class " in data and b"interface " not in data:
            yield b"PB" + data[2:]


def declaration_cases(reference):
    for text in [
        "class A {new(){}}",
        "class A {new(){}drop(){}}",
        "class A {new(){}drop(){}drop(){}}",
        "[Copy] struct A {new(){}drop(){}}",
        "class A<T> {pub v:T;new(x:T){self.v=x;}pub get(self):T{return self.v;}}",
        "class A{pub n:i32;pub b:bool;new(){self.n=1;self.b=true;}}class B:A{new(){super.new();}}",
        "class A{new(){}pub f<T>(self,x:T):T{return x;}} class B:A{new(){super.new();}}",
        "class A{new(){}pub f<const N:usize>(self,x:{u8;N}):usize{return N;}} class B:A{new(){super.new();}}",
        "class A{new(){}}class B:A{new(){super.new();}}class C:B{new(){super.new();}} fn f(a:A):A{return a;}",
        "class A{pub n:u8;new(){self.n=0;}}class B:A{new(){super.new();}}class C:B{new(){super.new();}}",
        "class A{new(){}}class B:A{new(){super.new();}} fn f<A>(x:A):A{return x;}",
        "interface I{read(self):i32;}class A:I{new(){}pub read(self):i32{return 1;}}fn read():I{return A.new();}",
        "interface I{f(self):i32;}class A:I{new(){}} class B:A{new(){super.new();}}fn f():I{return B.new();}",
        "interface I{read<T>(self,x:T):T;} fn f():I{return x;}",
        "interface I{get():i32;} fn f():I{return x;}",
        "interface I<T>{read(self):T;} class A<T>:I<T>{new(){}}fn f():I<i32>{return x;}",
        "interface I<T>{read(self):T;} class A:I<i32>{new(){}}fn f():I<i32>{return x;}",
        "interface I<T>{read(self):T;} fn f(a:(I<i32>,I<u8>)):I<i32>{return a.0;}",
        "interface I<T>{read(self):T;} fn f(a:(I<{i32;3}>,I<(i32,bool)>)):I<(i32,bool)>{return a.1;}",
        "interface I{read(self):i32;} struct A:I{new(){}} fn f():I{return A.new();}",
    ]:
        yield b"PQ" + project({"main.cl":text})[2:]
    for data in base_cases(reference):
        yield b"PQ" + data[2:]
    for data in inner_cases(reference):
        if b"class " not in data and b"interface " not in data and (b"fn " in data or b"struct " in data) and b"->" not in data:
            yield b"PQ" + data[2:]

def signature_cases(reference):
    for ty in ["()", "i8", "i16", "i32", "i64", "i128", "isize", "u8", "u16", "u32",
               "u64", "u128", "usize", "str", "string", "char", "f32", "f64", "bool",
               "{i8;0}", "{i32;1+2}", "{u8;0xff}", "(i32,bool,u128)", "((i8,u32),u64)",
               "Task<()>", "Task<i32>", "Task<(i32,bool)>", "Task<Task<i32>>", "Task<()=>i32>",
               "Task", "Task<i32,i32>", "Task<2>", "Unknown", "Missing<i32>",
               "(i32,var u8)=>f32", "var (i32)=>i32", "unsafe (bool)=>bool", "()=>async i32",
               "{u64;18446744073709551615}", "{();18446744073709551615}", "{i8;1/0}",
               "{u8;0b1010}", "({u8;9223372036854775807},bool)"]:
        yield b"PG" + project({"main.cl": f"fn f(x:{ty},var y:{ty}):{ty}{{return x;}}"})[2:]
    for text in [
        "fn main(){}",
        "fn main<T>(){}",
        "fn z<T>(x:T):T{return x;} fn f(x:i32){} fn a<T>(){} fn b(){}",
        "fn first(x:Missing){} fn second(y:Unknown){}",
        "const N:usize=2;fn f(x:{i32;N*2}):{i32;4}{return x;}",
        "class A{new(){}}fn f(var a:A,b:A):A{return b;}",
        "class A{new(){} pub get(self):i32{return 1;}pub change(var self){}}",
        "class A{n:A;new(){}drop(){}}fn f(x:A){}",
        "class A{b:B;new(){}}class B{a:A;new(){}}",
        "enum E{A(i32),B}fn f(x:E):E{return x;}",
        "enum E{A,B{n:u128,x:bool}}fn f(x:Task<E>){}",
        "enum E{A,A}fn f(x:E){}",
        "enum E{A{a:i32,a:i32}}",
        "enum E{A(E)}",
        "enum E{A(C)}class C{e:E;new(){}}",
        "enum E{A(i32),B}fn f(x:(E,E)){}",
        "[Copy] enum E{A(i32),B}fn f(x:E){}",
        "[Copy] class A{new(){}}fn f(x:A){}",
        "[Clone] class A{new(){}}fn f(x:A){}",
        "[Copy] class A{c:C;new(){}}class C{new(){}}",
        "[Copy] enum E{A(C)}class C{new(){}}",
        "struct S{n:i32;new(){self.n=1;}}fn f(x:S){}",
        "class A<T>{v:T;new(x:T){self.v=x;}}fn f(x:A<i32>){}",
        "class A<T=i32>{new(){}}fn f(x:A){}",
        "class A<T>{new(){}}fn f(x:A){}",
        "class A<T>{new(){}}fn f(x:A<3>){}",
        "class A<T>{new(){}}fn f(x:A<i32,u8>){}",
        "class A<T,U=T>{new(){}}fn f(x:A<i32>){}",
        "class A<const N:usize=2>{new(){}}fn f(x:A){}",
        "class A<const N:usize>{new(){}}fn f(x:A<3>){}",
        "class A<const N:usize>{new(){}}fn f(x:A){}",
        "class A<const N:usize>{new(){}}fn f(x:A<(i32,bool)>){}",
        "class A<T>{v:T;new(x:T){self.v=x;}}fn f(x:A<A<i32>>){}",
        "enum E<T>{A(T),B}fn f(x:E<u128>){}",
        "enum E<T>{A(T),B}fn f(x:E<(i32,u8)>){}",
        "enum E<const N:usize>{A({u8;N})}fn f(x:E<42>){}",
        "enum E<T>{A(T),B}fn f(x:E<E<u8>>){}",
        "class A{new(){}} class B:A{new(){super.new();}} fn f(a:A){}",
        "fn f():async i32{return 1;}",
        'extern "C" fn get():i32;',
    ]:
        yield b"PG" + project({"main.cl":text})[2:]
    for data in declaration_cases(reference):
        yield b"PG" + data[2:]
    for text in [
        "interface I{read(self):i32;}class C:I{new(){}read(self):i32{return 0;}}",
        "interface I{read(self):i32;}class C:I{new(){}pub read(var self):i32{return 0;}}",
        "interface I{read(self):i32;}class C:I{new(){}pub read(self):u32{return 0;}}",
        "interface I{read(self):i32;}class C:I{new(){}pub read(self):async i32{return 0;}}",
        "interface I{read(var self):i32;}class C:I{new(){}pub read(self):i32{return 0;}}",
        "interface I<T>{read(self):T;}class C:I<u32>{new(){}pub read(self):i32{return 0;}}",
        "interface I<T>{read(self):T;}class C:I<i32>{new(){}pub read(self):i32{return 0;}}",
        "interface I{}class C:I,I{new(){}}",
        "interface I{read(self):i32;read(self):i32;}",
        "enum Chain{Link(Box)}class Box{item:Chain;new(){}}",
        "fn f(v:shared f32){}",
        "fn f(v:shared bool){}",
        "fn f(v:shared u64){}",
        "class A<T:Copy>{new(){}}class C{new(){}}fn f(x:A<C>){}",
        "interface I{}class A<T:I>{new(){}}class C{new(){}}fn f(x:A<C>){}",
    ]:
        yield b"PG" + project({"main.cl": text})[2:]
    for constraint in ["Clone", "Copy", "Clone & Copy", "I<i32>", "I<bool>", "Missing"]:
        for ty in ["i32", "{i32;2}", "C", "D", "E<i32>"]:
            text = ("interface I<T>{} [Clone] class C:I<i32>{new(){}}"
                    "[Copy] class D{new(){}} class E<U>:I<U>{new(){}}"
                    f"class A<T:{constraint}>{{new(){{}}}}fn f(x:A<{ty}>){{}}")
            yield b"PG" + project({"main.cl": text})[2:]

def check_cases():
    """Additional converged contracts, with independently pinned outcomes."""
    # Retrying function values, returned loans and suspension.
    yield ('fn id<T>(v:T):T{return v;}fn other<T>(v:T):T{return v;}fn f(k:bool):i32{var h:(i32)=>i32=id;'
           'let b=h(1);if k{h=other;}return h(b);}'), 'E0397'
    yield ('fn one():i32{return 1;}fn two():i32{return 2;}fn choose(k:bool):()=>i32{return if k{one}'
           'else{two};}fn f():async i32{return 0;}fn main():i32{return choose(false)();}'), None
    yield ('class C{pub x:i32;new(){self.x=0;}}fn first(a:C,b:C):C{return a;}fn last(a:C,b:C):C{return b;}'
           'fn choose(k:bool):(C,C)=>C{return if k{first}else{last};}fn f(k:bool):i32{var a=C.new();'
           'var b=C.new();let y=choose(k)(a,b);a.x=1;return y.x;}'), 'E0381'
    yield ('class C{new(){} drop(){}}class D{pub c:C;new(){self.c=C.new();}drop(){}}'
           'fn f():C{let d=D.new();return d.c;}'), 'E0392'
    yield 'class C{new(){}}fn f(c:C):async C{return c;}', 'E0950'
    yield 'pub extern "C" fn f():i32 {return g();}fn g():async i32 {return 1;}', 'E0950'
    yield ('class C{pub x:i32;new(){self.x=0;}}class H{pub c:C;new(c:C){self.c=c;}}'
           'fn wrap(c:C):H{return H.new(c);}fn f():i32{var a=C.new();let h=wrap(a);a.x=1;return h.c.x;}'), None
    yield 'const VALUE:bool=3; fn main(){}', 'E0319'

    # Construction and typed constants.
    yield 'class C{pub x:i32;new(b:bool){if b{self.x=1;}}}', 'E0393'
    yield 'class C{pub x:i32;new(b:bool){if b{self.x=1;}else{self.x=2;}}}', None
    yield 'class C{pub x:i32;new(){self.x=self.x+1;}}', 'E0393'
    yield 'class C{pub x:i32;pub y:i32;new(){self.x=1;self.y=self.x+1;}}', None
    yield 'const X:i32=if true {4} else {false};fn f():i32{return X;}', 'E0320'
    yield 'const X:i32=if true {4} else {1/0};fn f():i32{return X;}', None
    yield 'const X:{u8;2}={1,2,3};fn f(){}', 'E0320'
    yield 'const A:bool=true; const X:i32=if A {3} else {2};fn f():i32{return X;}', None

    # Inherited receivers, class layouts and specialization of callable results.
    yield ('pub enum Link {End,Next(Node)} pub class Node {pub value:i32;pub next:Link;'
           'new(n:i32,link:Link) {value=n;next=link;};pub tail(self) : Node {return match next {'
           'Link.End=>self,Link.Next(n)=>n.tail()};}} pub fn main() : i32 {let root=Node.new(1,'
           'Link.Next(Node.new(2,Link.End)));let last=root.tail();return root.value+last.value;}'), None
    yield ('class A<T:Copy> {pub value:T;new(value:T) {self.value=value;'
           '} pub read(self):T {return self.value;}} class B<U:Copy>:A<U> {new(value:U) {super.new(value);'
           '}} class C<V:Copy>:B<V> {new(value:V) {super.new(value);'
           '} pub read(self):V {return super.read();}} fn make():A<i32> {return C<i32>.new(3);'
           '} fn main():i32 {var a=make();a.value=6;let b=C<u8>.new(2);return a.read()+b.read() as i32;}'), None
    yield ('class A<const N:usize> {pub values:{i32;N};new(values:{i32;N}) {self.values=values;'
           '} pub first(self):i32 {return self.values[0];}} class B<const M:usize>:A<M> {new(values:{i32;'
           'M}) {super.new(values);}} fn make():A<2> {return B<2>.new({3,4});'
           '} fn main():i32 {let value=make();return value.first();}'), None
    yield ('class A {pub value:i32;new(n:i32) {self.value=n;} pub read(self):i32 {return self.value;}'
           '} class B:A {new() {super.new(4);} pub read(self):i32 {return super.read()+2;}'
           '} class C:B {new() {super.new();} pub read(self):i32 {return super.read()+1;}'
           '} fn main():i32 {let c=C.new();return c.read()+c.value;}'), None
    yield ('class Animal {\n    pub age:i32\n    new() {self.age=3;}\n'
           '    pub read(self):i32 {return self.age;}\n    pub twice(self):i32 {return '
           'self.read()+self.read();}\n    pub add(var self) {self.age+=1;}\n}\nclass Cat:Animal {\n'
           '    pub color:i32\n    new() {super.new();self.color=7;}\n'
           '    pub read(self):i32 {return super.read()+self.color;}\n}\n'
           'fn listen(animal:Animal):i32 {return animal.twice();}\nfn make():Animal {return Cat.new();}\n'
           'fn main():i32 {\n    var cat=make();\n    cat.age += 2;\n    return cat.age+listen(cat);\n}\n'), None
    yield ('pub class Cell<T> {pub value:T;new(v:T) {value=v;}'
           '} pub fn read<T:Copy>(x:Cell<T>) : T {return x.value;'
           '} pub class Array<const N:usize> {pub values:{i32;N};new(v:{i32;N}) {values=v;}'
           '} pub fn main() : i32 {let c=Cell<i32>.new(3);let a=Array<2>.new({4,5});'
           'return read(c)+a.values[1];}'), None
    yield ('const OK:bool=false && 1/0==0;\nconst VALUE:i32=if OK {1/0} else {7}\n'
           'pub fn main() : i32{return VALUE;}'), None
    yield ('pub fn identity<T>(x:T) : T {return x;} pub fn select() : (i32)=>i32 {return identity;'
           '} pub fn main() : i32 {return select()(6);}'), None
    yield ('pub fn one() : i32 {return 1;} pub fn two() : i32 {return 2;'
           '} pub fn choose(b:bool) : ()=>i32 {return if b {one} else {two};'
           '} pub fn main() : i32 {return choose(false)();}'), None
    yield ('pub fn last<T,const N:usize>(values:{T;N}) : T {return values[N-1];'
           '} pub fn main() : i32 {return last({1,2,3});}'), None
    yield ('pub class A<T:Copy> {pub value:T;new(n:T) {value=n;}; pub read(self) : T {return value;}'
           '} pub fn main() : i32 {let a=A<i32>.new(7);let f:(A<i32>)=>i32=A<i32>.read;'
           'return f(a)+a.read();}'), None
    yield ('pub class A {pub value:i32;new(n:i32) {value=n;}; pub bump(var self) : () {value+=1;};'
           'drop() {bump();}} pub fn main() : i32 {let a=A.new(7);return a.value;}'), None

    # Check interface defaults even when there is no instantiation.
    yield ('pub interface Read {read(self):i32 {return self.value;}} pub class C:Read {pub value:i32;'
           'new() {self.value=7;}} pub fn main():i32 {let c=C.new();return c.read();}'), 'E0373'
    yield ('pub interface Read {read(self):i32 {return self.hidden();}'
           '} pub class C:Read {new() {} pub hidden(self):i32 {return 7;}'
           '} pub fn main():i32 {let c=C.new();return c.read();}'), 'E0373'
    yield 'pub interface Broken {read(self):i32 {return true;}} pub fn main():i32 {return 0;}', 'E0373'
    yield 'pub interface I { get<T=T>(self,x:T) : T} pub fn main() : () {}', 'E0900'
    yield 'pub interface I { get<T=U,U=i32>(self,x:T) : T} pub fn main() : () {}', 'E0900'
    yield 'pub interface I<T=Missing> {} pub fn main() : () {}', 'E0900'
    yield 'pub interface I<T=T> {} pub fn main() : () {}', 'E0900'
    yield 'pub interface I<T=U,U=i32> {} pub fn main() : () {}', 'E0900'
    yield 'pub interface I { read(self) : Missing} pub fn main() : () {}', 'E0900'
    yield 'pub interface I<T:Missing> {} pub fn main() : () {}', 'E0400'

    # Receiver access and visibility of bound methods.
    yield 'fn main():i32 {return core.option.unwrap_or(core.option.Option.None,7);}', None
    yield ('pub class C { value:i32;new(n:i32) {value=n;};  secret(self) : i32 {return value;};'
           'pub read(self) : i32 {return secret();};drop() {value+=1;}'
           '} pub fn main() : i32 {let c=C.new(7);return c.read();}'), None
    yield ('pub class C<T:Copy> { value:T;new(n:T) {value=n;};  secret(self) : T {return value;};'
           'pub read(self) : T {return secret();};drop() {let n=value;}'
           '} pub fn main() : i32 {let a=C<i32>.new(3);let b=C<i64>.new(4);return a.read()+b.read() as i32;}'), None
    yield ('pub class C<T:Copy> {new() {}   secret<U:Copy>(x:U) : U {return x;};'
           'pub expose() : (i32)=>i32 {return C<T>.secret<i32>;}'
           '} pub fn main() : i32 {let f=C<i32>.expose();return f(7);}'), None
    yield ('pub class C<T:Copy> {new() {}   secret<U:Copy>(x:U) : U {return x;};'
           'pub expose() : (i32)=>i32 {return C<T>.secret<i32>;}'
           '} pub fn relay<T:Copy>(x:T) : i32 {let f=C<T>.expose();return f(7);'
           '} pub fn main() : i32 {return relay(1);}'), None
    yield ('pub class C {new() {}   secret(self) : i32 {return 7;}} pub fn main() : i32 {let f=C.secret;'
           'return f(C.new());}'), 'E0352'
    yield ('pub class C {new() {}   secret() : i32 {return 7;}} pub fn main() : i32 {let f=C.secret;'
           'return f();}'), 'E0352'
    yield ('pub class C<T:Copy> {new() {}   secret<U:Copy>(x:U) : U {return x;}'
           '} pub fn main() : i32 {return C<i32>.secret<i32>(7);}'), 'E0352'

    # Ties to even, the next decimal digit and subnormal rounding.
    for ty in ("f32", "f64"):
        for literal in ("0.0", "-0.0", "0.1", "1.25", "1.000000059604644775390625",
                        "1.000000059604644775390626",
                        "1.00000000000000011102230246251565404236316680908203125",
                        "0." + "0" * 44 + "14", "0." + "0" * 323 + "49"):
            yield f"fn f():{ty}{{return {literal};}}", None


def body_cases():
    for source, _ in check_cases():
        yield b"PY01" + project({"main.cl": source})[4:]
    for ty in ["i8", "i16", "i32", "i64", "i128", "isize", "u8", "u16", "u32",
               "u64", "u128", "usize"]:
        for op in ["+", "-", "*", "/", "%", "&", "|", "^", "<<", ">>", "==", "!=", "<",
                   "<=", ">", ">="]:
            result = "bool" if op in ("==", "!=", "<", "<=", ">", ">=") else ty
            text = f"fn op(x:{ty},y:{ty}):{result}{{return x{op}y;}}"
            yield b"PY" + project({"main.cl": text})[2:]
        for value in ["-1", "255", "0xffff", "0b0101", "1_012", "1u64", "0", "1<<3",
                      "340282366920938463463374607431768211455",
                      "340282366920938463463374607431768211456", "!1"]:
            yield b"PY" + project({"main.cl": f"fn lit():{ty}{{return {value};}}"})[2:]
    for text in [
        "fn main(){}", "fn main():i32{return 0;}", "fn f(){return;}",
        "fn f(x:i32):i32{return x;}", "fn f(_:i32,x:u8):u8{return x;}",
        "fn one():i32{return 1;}fn f():i32{return one()+one();}",
        "fn main():i32{return add(2,3);}fn add(x:i32,y:i32):i32{return x+y;}",
        "fn f(x:i32):i32{let x=x+1;let x=x*2;return x;}",
        "fn f(x:i32):i32{let a=1;let b=a;return x+(b*2);}",
        "fn main(){let _=1;let a=();let _=a;}",
        "fn f(x:bool,y:bool):bool{return !x || y && x;}",
        "fn f(x:bool):i32{return x as i32;}",
        "fn f(x:i64):u8{return x as u8;}", "fn f(v:f32):f32{return -v;}",
        "fn f(v:f64,w:f64):f64{return v*w;}", "fn f():bool{return true;}",
        "fn f():char{return 'a';}", 'fn f():str{return "text";}',
        "fn f(){let x=2;var y=x;y+=2;y*=x;}", "fn f(var a:i32){a+=1;}",
        "fn inc(var a:i32){a+=1;}fn f(x:i32):i32{var y=x;inc(y);return y+2;}",
        "fn bump(var n:i32){n+=1;}fn test(var n:i32){bump(n);}",
        "fn f(b:bool):i32{return if b {1}else{0};}",
        "fn f(b:bool):i32{if b{return 1;}else{return 2;}}",
        "fn f(n:i32):i32{if n<1{return 1;}return n*f(n-1);}",
        "fn f(n:i32):i32{return if n<1{1}else if n<3{2}else{3};}",
        "fn f(n:i32):i32{var k=0;while k<n{k+=1;}return k;}",
        "fn f(n:i32){loop{if n==0{break;}continue;}}",
        "fn f():i32{while true{continue;}}", "fn f():i32{while true{break;}}",
        "fn f(n:i32){if n>0{let n=1;}let k=n;}",
        "fn even(x:i32):bool{return x==0||odd(x-1);}fn odd(x:i32):bool{return x!=0&&even(x-1);}",
        "const N:i32=1+2;fn f(x:i32):i32{return x+N;}",
        "fn f(n:u64):bool{return 0<n;}", "fn f(n:u64):u64{return 1+n;}",
        "fn main(x:i32){}", "fn main():bool{return true;}", "fn main():i32{}",
        "fn f():i32{return;}", "fn f():bool{return 1;}", "fn f(){return true;}",
        "fn f(){break;}", "fn f(){continue;}", "fn f(x:i32,x:u32){}",
        "fn f(){let x=1;x=2;}", "fn f(x:i32){var x=2;}",
        "fn f():i32{return bad;}", "fn f(){bad();}",
        "fn f(x:i32){}fn main(){f(false);}", "fn f(x:i32){}fn main(){f();}",
        "fn f(var x:i32){}fn main(){f(1);}", "fn f(var x:i32){}fn main(){let x=1;f(x);}",
        "fn f(x:bool):bool{return x+x;}", "fn f(x:u32):u32{return -x;}",
        "fn f(x:i32):bool{return x as bool;}", "fn f(){let x:bool=1;}",
        "fn f(b:bool):i32{return if b{1};}", "fn f(){if 1{}}",
        "fn f(x:i32){if x==0{let a=1;}let b=a;}",
        "fn f(){let a=q;}fn g(){let b=r;}fn main(x:i32){}",
    ]:
        yield b"PY" + project({"main.cl": text})[2:]
    for text in (*refinement_cases(), *conflict_cases()):
        yield b"PY01" + project({"main.cl": text})[4:]
    for text, _ in (*returned_cases(), *provenance_cases()):
        yield b"PY01" + project({"main.cl": text})[4:]
    yield from specialization_cases()


def specialization_cases():
    for ty in ["i8", "i16", "i32", "i64", "i128", "isize", "u8", "u16", "u32",
               "u64", "u128", "usize", "bool", "char", "str", "f32", "f64"]:
        for call in ["id(x)", f"id<{ty}>(x)", "id(id(x))", "id(other(x))"]:
            text = (f"fn f(x:{ty}):{ty}{{return {call};}}"
                    "fn id<T>(v:T):T{return v;}fn other<U>(x:U):U{return id(x);}")
            yield b"PY" + project({"main.cl": text})[2:]
    for text in [
        "fn id<T>(x:T):T{return x;}fn main():i32{return id(1);}",
        "fn id<T>(x:T):T{return x;}fn f():u64{return id(1);}",
        "fn id<T>(x:T):T{return x;}fn main(){id(1);id(true);id(2);id<u64>(3);}",
        "fn recur<T>(x:T):T{return recur(x);}fn main(){recur(1);}",
        "fn left<T>(x:T):T{return right(x);}fn right<T>(x:T):T{return left(x);}fn main(){left(1);}",
        "fn select<T>(a:T,b:T,p:bool):T{return if p{a}else{b};}fn f(v:u64):u64{return select(0,v,true);}",
        "fn dup<T:Copy>(a:T):T{return a;}fn main(){dup(2);}",
        "fn first<T,U>(a:T,b:U):T{return a;}fn main(){first(true,1);first(false,2);}",
        "fn foo<T=i32>(){}fn main(){foo();foo<u32>();}",
        "fn c<const N:usize>():usize{return N;}fn main(){c<3>();c<4>();c<3>();}",
        "fn c<const N:usize=4>():usize{return N;}fn main(){c();c<4>();}",
        "fn c<const N:usize>():usize{let N=N;return N;}fn main(){c<5>();}",
        "fn f<T>(x:T,y:T){}fn g(x:i32,y:u8){f(x,y);}",
        "fn f<T>(x:T){}fn main(){f();}",
        "fn f<T>(){}fn main(){f();}",
        "fn f<T>(){}fn main(){f<u32,i32>();}",
        "fn f<T>(){}fn main(){f<3>();}",
        "fn f<T>(a:T):T{return a;}fn main(){f<bool>(1);}",
        "fn f<T>(a:T):T{return a;}fn main():i32{return f<bool>(true);}",
        "fn f(){}fn main(){f<u32>();}",
        "fn f<T,T>(a:T):T{return a;}fn main(){f(0);}",
        "fn f<T>(v:T):T{return v+v;}fn main(){f(3);}",
        "fn f<T>(v:T):T{return -v;}fn main(){f(3);}",
        "fn f<T>(v:T):bool{return v<v;}fn main(){f(3);}",
        "fn f<T>(v:T):T{return 1;}fn main(){f(3);}",
        "fn f<T>(v:T):T{return v;}fn main(){f(1+2);f(1u64);}",
        "interface I{}fn f<T:I>(v:T){}fn main(){f(1);}",
    ]:
        yield b"PY" + project({"main.cl": text})[2:]
    yield from product_cases()


def product_cases():
    for ty in ["i8","i16","i32","i64","i128","isize","u8","u16","u32","u64","u128","usize"]:
        for text in [
            "fn pair(a:T,b:bool):(T,bool){return (a,b);}",
            "fn f(v:(T,bool)):T{return v.0;}",
            "fn f((a,b):(T,bool)):T{return a;}",
            "fn f(x:T):T{let (a,b)=(x,true);return a;}",
            "fn f(x:T):T{let ((a,b),c)=((x,true),1);return a;}",
            "fn f(a:T):{T;3}{return {a,1,2};}",
            "fn f(a:{T;3}):T{return a[1];}",
            "fn f(a:{T;3}):T{let {x,..,z}=a;return x+z;}",
            "fn f(a:{T;3}):T{let copy=a;return copy[2];}",
            "fn f(a:T):T{var x={a,a};x[1]=a;return x[1];}",
            "fn f(x:T):T{var a=(x,1);a.0+=x;return a.0;}",
            "fn f(x:T):T{let a:(T,T)=(x,0);let (v,..)=a;return v;}",
            "fn f(x:T):T{let a={x,x};let {v,_}=a;return v;}",
            "fn f(a:T):T{let {v,_}={a,a};return v;}",
        ]:
            yield b"PY" + project({"main.cl": text.replace("T", ty)})[2:]
    for text in [
        "fn f(a:i32){let (x,y)=a;}",
        "fn f(a:(i32,i32)){let (x,y,z)=a;}",
        "fn f(a:(i32,i32)){let (x,x)=a;}",
        "fn f(a:{i32;3}){let {x,y}=a;}",
        "fn f(a:(i32,bool)){let x=a.3;}",
        "fn f(a:(i32,bool)){let x=a.missing;}",
        "fn f(a:i32){let x=a[0];}",
        "fn f(a:{i32;2},i:i32){let x=a[i];}",
        "fn f(a:{i32;2}){a[0]=1;}",
        "fn f(x:{i32;3}):i32{let {..,x}=x;return x;}",
        "fn f(x:{i32;3}):i32{let {a,..,b}=x;return a+b;}",
        "fn f():{i32;0}{return {};}",
        "fn f(){let x={};}",
        "fn f(x:i32){let a=(x,true);let (_,b)=a;}",
        "fn f(x:i32){let a=((x,true),x);let ((b,_),_)=a;}",
        "fn f(x:i32){let a=(x,true);let (y,z)=(a,x);let b=y.0;}",
        "fn f(x:i32){let a=(x,true);let (y,z)=(a,x);let b=y.1;}",
        "fn f(x:i32){let a={x,x};let b=a[true];}",
        "fn f(x:i32){let a={x,false};}",
        "fn f(x:i32){let a=(x,);let (b,)=a;}",
        "fn f(x:u8){var y=x;y<<=1;}",
        "fn f(x:bool){var y=x;y+=x;}",
        "fn f(x:bool){var y=x;y=true;}",
        "fn f(x:i32){let a=((x,true),x);let (b,..)=a;let (n,_)=b;}",
        "fn id<T>(v:T):T{return v;}fn f(v:(u8,bool)):(u8,bool){return id(v);}",
    ]:
        yield b"PY" + project({"main.cl": text})[2:]

    yield from ownership_cases()


def ownership_cases():
    for ty in ["enum E{A(i32),B}", "class E{new(){}}"]:
        for text in [
            "fn f(v:E):E{return v;}",
            "fn f(v:E):E{return v;}fn g(v:E):E{return f(v);}",
            "fn f(v:E){let alias=v;}",
            "fn f(v:E):(E,bool){return (v,true);}",
            "fn f(v:E):{E;1}{return {v};}",
            "fn f(var v:E):(E,bool){return (v,true);}",
            "fn f(var v:E):{E;1}{return {v};}",
            "fn a(v:E):E{return b(v);}fn b(v:E):E{return a(v);}",
            "fn a(x:E,y:E):(E,E){return (x,y);}",
            "fn f(x:E,y:E):(E,i32){return (x,2);}",
            "fn f(x:E,y:E):(E,i32){return (y,2);}",
            "fn save(x:E):(E,bool){return (x,true);}fn f(x:E):(E,bool){return save(x);}",
            "fn f(x:E):(E,bool){return save(x);}fn save(x:E):(E,bool){return (x,true);}",
            "fn f(x:E,y:E):(E,bool){return save(y,x);}fn save(x:E,y:E):(E,bool){return (x,true);}",
            "fn a(x:E){b(x);}fn b(x:E){a(x);save(x);}fn save(x:E):(E,bool){return (x,true);}",
            "fn top(x:E){a(x);b(x);}fn a(y:E){save(y);}fn b(z:E){save(z);}fn save(x:E):(E,bool){return (x,true);}",
            "fn a(x:E){let y=x;a(y);}",
            "fn read(x:E):E{return x;}fn f(x:E):E{return read(x);}",
            "fn f(x:E){let y=x;y=x;}",
        ]:
            yield b"PY" + project({"main.cl": ty+text})[2:]
    for count in (1, 2, 8, 65, 128):
        chain = [f"fn f{i}(v:E){{f{i+1}(v);}}" for i in range(count)]
        sink = f"fn f{count}(v:E):(E,bool){{return (v,true);}}"
        for order in (chain+[sink], [sink]+list(reversed(chain))):
            yield b"PY" + project({"main.cl": "enum E{Value}"+''.join(order)})[2:]
    for text in [
        "fn f(x:(i32,i32)):i32{let (a,b)=x;return x.0+b;}",
        "fn f(x:(i32,i32)){while true{let (a,b)=x;break;}}",
        "fn f(var x:(i32,i32)){let (a,b)=x;}",
        "fn f(x:(i32,i32)){let (a,b)=x;let z=x;}",
        "fn f(x:(i32,i32)){let (a,b)=x;let x=2;}",
        "fn f(x:{i32;2}){let a=x;a[0]=1;}",
        "fn f(var x:{i32;2}){var alias=x;alias[0]=2;}",
        "fn f(var x:{i32;2},var y:{i32;2}){var alias=x;alias=y;}",
        "fn f(x:{i32;2}){let y=x;y=x;}",
    ]:
        yield b"PY" + project({"main.cl": text})[2:]
    for text in [
        "fn send(v:E){let y=v;sink(y);}",
        "fn send(var v:E){sink(v);}",
        "fn send(v:E){let y=v;sink(v);}",
        "fn send(v:E){let y=v;sink(y);}fn f(){bad();}",
        "fn send(v:E){sink(v);}",
        "fn send(v:E,w:E){sink(v);sink(w);}",
        "fn send(v:E,w:E){let a=v;let b=w;sink(a);sink(b);}",
        "fn send(v:E){if true{sink(v);}}",
        "fn send(var v:E,var w:E){v=w;}",
        "fn send(v:E){let y=v;var z=y;}",
    ]:
        yield b"PY" + project({"main.cl": "enum E{A(i32),B}fn sink(x:E):(E,bool){return (x,true);}"+text})[2:]
    yield from member_cases()


def member_cases():
    for ty in ["i8","i16","i32","i64","i128","isize","u8","u16","u32","u64","u128","usize","bool","char"]:
        model = ("class Box{value:T;new(x:T){self.value=x;}"
                 "pub get(self):T{return self.value;}"
                 "pub set(var self,x:T){self.value=x;}}")
        for text in [
            "fn make(x:T):Box{return Box.new(x);}",
            "fn read(box:Box):T{return box.get();}",
            "fn read(box:Box):T{return box.value;}",
            "fn change(var box:Box,x:T){box.set(x);}",
            "fn run(x:T):T{let box=Box.new(x);return box.get();}",
            "fn run(x:T):T{var box=Box.new(x);box.set(x);return box.get();}",
        ]:
            yield b"PY" + project({"main.cl": (model+text).replace("T",ty)})[2:]
        for text in [
            "fn f(x:T):E{return E.A(x);}", "fn f():E{return E.B;}",
            "fn f(x:T):E{return E.Pair(x,true);}",
            "fn f(x:T,b:bool):E{return if b{E.A(x)}else{E.B};}",
        ]:
            yield b"PY" + project({"main.cl": ("enum E{A(T),B,Pair(T,bool)}"+text).replace("T",ty)})[2:]
    for text in [
        "class A{new(){}}fn f():A{return A.new();}",
        "class A{new(){}}fn f():A{return A.new(1);}",
        "class A{x:i32;new(x:i32){self.x=x;}}fn read(a:A):i32{return a.x;}",
        "class A{pub x:i32;new(x:i32){self.x=x;}}fn read(a:A):i32{return a.x;}",
        "class A{pub x:i32;new(){self.x=0;}}fn f(var a:A){a.x=1;}",
        "class A{pub x:i32;new(){self.x=0;}}fn f(a:A){a.x=1;}",
        "class A{new(){}}fn f(a:A){a.bad();}",
        "class A{new(){}get(self):i32{return 1;}}fn f(a:A):i32{return a.get();}",
        "class A{new(){}get(self):i32{return 1;}pub read(self):i32{return self.get();}}",
        "class A{new(){}pub change(var self){}}fn f(a:A){a.change();}",
        "class A{new(){}pub answer():i32{return 42;}}fn main():i32{return A.answer();}",
        "class A{new(){}}class B{pub a:A;new(v:A){self.a=v;}}fn f(v:A):B{return B.new(v);}",
        "class A{new(){}}class B{pub a:A;new(v:A){self.a=v;}}fn f(b:B):A{return b.a;}",
        "class A{new(){}}enum E{A(A)}fn f(v:A):E{return E.A(v);}",
        "enum E{A(i32),B}fn f():E{return E.B();}",
        "enum E{A(i32),B}fn f():E{return E.A();}",
        "enum E{A(i32),B}fn f():E{return E.A;}",
        "enum E{A(i32),B}fn f():E{return E.Missing;}",
        "enum E{A(i32),B}fn f():E{return E.Missing(1);}",
        "enum E{A(i32),B}fn f():E{return E.A(false);}",
        "enum E<T>{A(T),B}fn f():E<i32>{return E.A(42);}",
        "enum E<T>{A(T),B}fn f():E<i32>{return E.B;}",
        "enum E<T>{A(T),B}fn f(x:u8):E<u8>{return E.A(x);}",
        "class A{new(){}}fn f(x:A,y:A):bool{return x==y;}",
        "class A{new(){}}fn f(x:A,y:A):bool{return x!=y;}",
    ]:
        yield b"PY" + project({"main.cl": text})[2:]
    yield from match_cases()


def match_cases():
    for ty in ["i8","i16","i32","i64","i128","isize","u8","u16","u32","u64","u128","usize"]:
        for text in [
            "fn f(v:T):T{return match v{0=>1,_=>0};}",
            "fn f(v:T):T{return match v{n if n>0=>n,_=>0};}",
            "fn f(v:T):T{return match v{0=>{let k:T=1;k},n=>n};}",
            "fn f(v:T):T{return match v{0=>1,1=>0};}",
            "fn f(v:T):T{return match v{n=>n,0=>0};}",
            "fn f(v:T):T{return match v{n if n>0=>n};}",
            "fn f(v:T):T{return match v{n=>n}+v;}",
            "fn f(v:(T,bool)):T{return match v{(n,true)=>n,_=>0};}",
            "fn f(v:{T;2}):T{return match v{{x,..}=>x};}",
            "enum E{A(T),B}fn f(v:E):T{return match v{E.A(x)=>x,E.B=>0};}",
            "enum E{A(T),B}fn f(v:E):T{return match v{E.A(x) if x>0=>x,_=>0};}",
            "enum E{A(T),B}fn f(v:E):T{return match v{E.A(1)=>1,E.B=>0};}",
            "enum E{A(T),B}fn f(v:E):T{return match v{E.A(1)=>1,E.A(x)=>x,E.B=>0};}",
            "enum E{A(T),B}fn f(v:E):T{return match v{E.B=>0,E.A(x)=>x,_=>1};}",
            "enum E{A(T,T),B}fn f(v:E):T{return match v{E.A(a,b)=>a+b,E.B=>0};}",
            "enum E{A{x:T,y:bool},B}fn f(v:E):T{return match v{E.A{x,..}=>x,E.B=>0};}",
        ]:
            yield b"PY" + project({"main.cl": text.replace("T", ty)})[2:]
    for text in [
        "fn f(x:bool):i32{return match x{true=>1,false=>0};}",
        "fn f(x:bool):i32{return match x{false=>0};}",
        "fn f(x:bool):i32{return match x{true if x=>1,false=>0};}",
        "fn f(x:bool):i32{return match x{true=>1,false=>0,_=>2};}",
        "fn f(x:bool):i32{match x{true=>{return 1;},false=>{return 0;}};}",
        "fn f(x:bool):i32{let z=match x{true=>1,false=>0};return z;}",
        "fn f(x:i32):i32{return match x{-1=>0,n=>n};}",
        "fn f(x:i32):i32{return match x{y if 1=>1,_=>0};}",
        "fn f(x:i32):i32{return match x{true=>1,_=>0};}",
        "fn f(x:char):i32{return match x{'a'=>1,_=>0};}",
        "fn f(x:i32):i32{return match x{y=>{let z=y+2;z}};}",
        "fn f(x:i32):i32{let y=match x{a=>a};return a;}",
        "fn f(x:i32):i32{return match x{a=>match a{0=>1,n=>n}};}",
        "enum E{A(i32),B}fn f(v:E):i32{return match v{E.A=>1,_=>0};}",
        "enum E{A(i32),B}fn f(v:E):i32{return match v{E.Bad=>1,_=>0};}",
        "enum E{A(i32),B}fn f(v:E):i32{return match v{E.A(x,x)=>1,_=>0};}",
        "enum E{A(i32),B}fn f(v:E):i32{return match v{E.A(x) if x>0=>x,E.B=>0};}",
        "enum E{A(i32)}fn f(v:E):i32{return match v{E.A(x)=>x};}",
        "enum E{A(i32),B}fn f():i32{return match E.A(1){E.A(x)=>x,E.B=>0};}",
        "enum E{A{x:i32,y:bool},B}fn f(v:E):i32{return match v{E.A{x}=>x,E.B=>0};}",
        "enum E{A{x:i32,y:bool},B}fn f(v:E):i32{return match v{E.A{x:z,y:_}=>z,E.B=>0};}",
    ]:
        yield b"PY" + project({"main.cl": text})[2:]

    yield from primitive_calls()


def primitive_calls():
    for text in [
        "fn f(){assert(true);}", "fn f(){assert();}", "fn f(){assert(1);}",
        "fn f(a:bool){assert(!a);}", "fn f(){print(1);println(false);}",
        'fn f(){println("hello");}', "fn f(){print('q');}", "fn f(){print(());}",
        "fn f(s:str):usize{return s.len();}", "fn f(s:str):bool{return s.is_empty();}",
        "fn f(s:str):u8{return s.at(0);}", "fn f(s:str):u8{return s.byte_at(0);}",
        "fn f(s:str):u8{return s[1];}", "fn f(s:str):str{return s.slice(0,2);}",
        'fn f(s:str):bool{return s.starts_with("a");}',
        'fn f(s:str):bool{return s.ends_with("b");}',
        "fn f(s:str):str{return s.copy();}", "fn f(s:str):usize{return str_byte_len(s);}",
        "fn f(s:str):u8{return str_byte_at(s,2);}", "fn f(){write_byte(3);}",
        'fn f():str{return "abc"+"def";}', 'fn f(x:str):str{return x+"test";}',
        'fn f(x:str):str{return ""+x;}', 'fn f(x:str):str{return x+"";}',
        "fn f(x:str,y:str):bool{return x==y;}", "fn f(x:str,y:str):bool{return x!=y;}",
        "fn f(v:u32):char{return unicode_scalar_or_replacement(v);}",
        "fn f(s:str){s.len(1);}", "fn f(s:str){s.at(false);}",
        "fn f(s:str){s.slice(1);}", "fn f(s:str){str_byte_len(s,s);}",
    ]:
        yield b"PY" + project({"main.cl": text})[2:]
    for text in [
        "class A{new(){}}fn f(v:A){}fn main(){f(A.new());}",
        "class A{new(){}}fn f(v:A,u:A){}fn main(){f(A.new(),A.new());}",
        "class A{new(){}}fn f(var v:A){}fn main(){f(A.new());}",
        "fn f(a:Array<i32>):i32{return a[1];}",
        "fn f(a:Array<i32>):usize{return a.len();}",
        "fn f(a:Array<i32>):i32{return a.at(0);}",
        "fn f(a:Array<i32>):bool{return a.is_empty();}",
    ]:
        yield b"PY" + project({"main.cl": text})[2:]
    for text in [
        'extern "C" fn getchar():i32;fn f():i32{unsafe*{return getchar();}}',
        'extern "C" fn getchar():i32;fn f():i32{return getchar();}',
        'extern "C" fn putchar(x:i32):i32;fn f(){unsafe*{putchar(0);}}',
        'extern "C" fn getchar():i32;fn f(){unsafe*{getchar();}getchar();}',
        "fn f(){unsafe*{let i=0;}}", "fn f(){unsafe*{unsafe*{assert(true);}}}",
        "class Box<T>{pub value:T;new(x:T){self.value=x;}drop(){}}fn f(a:Box<i32>):i32{return a.value;}",
        "class Box<T>{pub value:T;new(x:T){self.value=x;}}fn read<T>(a:Box<T>):T{return a.value;}fn f(a:Box<i32>):i32{return read(a);}",
        "fn fst<T>(a:(T,bool)):T{return a.0;}fn f(a:(i32,bool)):i32{return fst(a);}",
        "fn fst<T>(a:[T;2]):T{return a[0];}fn f(a:[i32;2]):i32{return fst(a);}",
        "fn f(var a:Array<i32>){a[1]=5;}", "fn f(a:Array<i32>){a[1]=5;}",
        "fn f(a:Array<i32>):usize{return a.capacity();}", "fn f(var a:Array<i32>){a.clear();}",
        "fn f(a:Array<i32>):i32{return a[1];}", "fn f(var a:Array<i32>):i32{return a[1];}",
        "fn f(a:Array<i32>):i32{return a[false];}", "fn f(a:Array<i32>):i32{return a[0]+a[1];}",
    ]:
        yield b"PY" + project({"main.cl": text})[2:]
    for text in [
        "fn f():Array<i32>{let v:Array<i32>=[];return v;}",
        "fn f():Array<i32>{var v:Array<i32>=[];v.push(5);return v.copy();}",
        "fn f(a:Array<i32>):Array<i32>{return a.copy();}",
        "fn f(var a:Array<i32>){a.push(1);a.pop();}", "fn f(var a:Array<i32>){a.reserve(10);}",
        "fn f(var a:Array<i32>){a.set(1,2);}", "fn f():usize{let a:Array<i32>=[1,2,3];return a.len();}",
        "class A{pub x:i32;new(){self.x=0;}}fn f(var a:Array<A>){a[0].x=0;}",
        "class A{pub x:i32;new(){self.x=0;}}fn f(a:Array<A>):i32{return a[0].x;}",
        "enum E{A{x:i32,y:bool}}fn f():E{return E.A{y:true,x:8};}",
        "enum E{A{x:i32,y:bool}}fn f():E{return E.A{x:8};}",
        "enum E{A{x:i32,y:bool}}fn f():E{return E.A{x:8,x:2};}",
        "enum E{A{x:i32,y:bool}}fn f():E{return E.A{z:8};}",
        "enum E{A(i32)}fn f():E{return E.A{x:8};}",
    ]:
        yield b"PY" + project({"main.cl": text})[2:]

    for body in (
        "return (a,a);",
        "let b = E.A; return (b,a);",
        "let b = a; return (b,a);",
        "let v=(a,b); return (v.0,v.1);",
        "let v=(a,b); return (v.0,v.0);",
        "let v=(a,b); if c {let x=v.0;} return (v.0,v.1);",
        "let v=(a,b); if c {let x=v.0;} else {let x=v.1;} return v;",
        "let v=(a,b); if true {return v;} return (v.0,v.0);",
        "let v=(a,b); if false {let x=v.0;} return v;",
        "var v=(E.A,E.B); if c {let x=(v.0,E.A);v.0=E.A;} return (v.0,v.1);",
        "var v=(E.A,E.B); if c {let x=(v.1,E.A);return x;} return (v.0,v.1);",
    ):
        text = "enum E{A,B}fn f(a:E,b:E,c:bool):(E,E){" + body + "}"
        yield b"PY" + project({"main.cl": text})[2:]

    for path in (*task_sources(), *dispatch_sources()):
        yield b"PY" + project({"main.cl": path.read_bytes()})[2:]
    for text in (*task_cases(), *shared_cases(), *constructor_owner_cases(), *callable_cases()):
        yield b"PY" + project({"main.cl": text})[2:]
    for text in storage_cases():
        yield b"PY" + project({"main.cl": text})[2:]


def dispatch_sources():
    import lab
    for name in (
        "file_read", "file_write", "tcp_echo", "clust_iteration", "clust_string", "classes",
        "clust_animals", "clust_dynamic", "clust_generic_dynamic", "virtual_methods",
        "clust_closures", "function_values", "borrowed_callables", "private_members",
        "clust_weak", "clust_weak_backedge", "clust_generic_inheritance", "interfaces",
        "borrowed_storage", "borrowed_storage_write", "borrowed_classes", "clust_weak_identity",
        "clust_captures", "enum_refinement", "storage_modes",
    ):
        yield lab.REFERENCE / "examples" / name / "main.cl"
    yield lab.REFERENCE / "performance" / "puro-db" / "backedge.cl"


def callable_cases():
    """Exercise direct values and indirect results at different positions."""
    yield "fn inc(v:i32):i32{return v+1;}fn f():i32{let g:(i32)=>i32=inc;return g(2);}"
    yield "fn id<T>(v:T):T{return v;}fn f():i32{let g:(i32)=>i32=id;return g(2);}"
    yield "fn id<T>(v:T):T{return v;}fn f():i32{let g=id<i32>;return g(2);}"
    yield "fn f(g:(i32)=>i32):i32{return g(3);}"
    yield "fn f(g:()=>bool):bool{return g();}"
    for source in ("a", "b"):
        fn = "enum E{A,B}fn choose(a:E,b:E):E{return " + source + ";}"
        for owner in ("let x=a;", "let x=E.A;"):
            yield fn + "fn f(a:E,b:E):E{let g:(E,E)=>E=choose;" + owner + "return g(x,b);}"
    for op in ("==", "!="):
        yield 'fn f(s:str):bool{return s.slice(0,1)' + op + '"a";}'
    for expr in ("a.copy()", "b.0.copy()"):
        yield "fn f(a:{u8;4},b:({u8;4},bool)):{u8;4}{return " + expr + ";}"

    yield from write_cases()
    yield from forwarding_cases()


def write_cases():
    """Only these fixtures must reach the write pass. Keep early errors separate."""
    resource = "class R{pub x:i32;new(x:i32){self.x=x;}drop(){}}"
    pair = "class P{pub a:R;pub b:R;new(y:R,x:R){self.a=x;self.b=y;}}"
    for write in ("p.a=v;", "p.b=v;", "p.b=v;p.a=v;", "p.a=v;p.b=v;"):
        yield (resource + pair + "fn main():i32{let a=R.new(1);let b=R.new(2);"
               "let c=R.new(3);let v=c;var p=P.new(a,b);" + write + "return p.a.x+p.b.x;}")
    for use in ("return x.x;", "return 4;"):
        yield (resource + "enum Maybe{None,Some(R)} fn main():i32{let x=R.new(4);"
               "let y=Maybe.Some(x);" + use + "}")
    for val in ("source", "z"):
        for after in ("", "p.a = w;", "return;"):
            yield (resource+pair+"fn set(var p:P,source:R, other:R){let z=R.new(9);let w=other;let v="+val+";p.a=v;"+after+"}")
    for value in ("x", "a", "y"):
        yield (resource+"fn set(var t:(R,R),x:R,y:R){let a=R.new(5);let v="+value+";t.0=v;}")
    for index in ("0", "1", "i"):
        for value in ("x", "a"):
            yield (resource+"fn set(var t:{R;2},x:R,i:usize){let a=R.new(5);let v="+value+";t["+index+"]=v;}")
    for body in ("if c{p.a=v;}else{p.b=w;}", "p.a=w;if c{p.a=v;}", "p.a=v;p.b=w;", "p.b=v;p.a=w;"):
        yield (resource+pair+"fn set(var p:P,x:R,y:R,c:bool){let v=x;let w=y;"+body+"}")


def forwarding_cases():
    resource = "class R{pub x:i32;new(x:i32){self.x=x;}drop(){}}"
    pair = "class P{pub a:R;pub b:R;new(y:R,x:R){self.a=x;self.b=y;}}"
    setter = "fn set(var p:P,x:R){let v=x;p.a=v;}"
    for source in ("x", "y", "local"):
        for caller in ("", "let w=y;p.b=w;", "let w=y;p.a=w;"):
            yield (resource+pair+setter+"fn outer(var p:P,x:R,y:R){let local=R.new(8);"+caller+
                   "set(p,"+source+");}")
    for length in (2, 4, 8, 30, 31, 62, 63, 64):
        links = "".join("fn f%d(var p:P,x:R,y:R){let v=y;p.b=v;f%d(p,x,y);}" % (i, i+1)
                        for i in range(length))
        yield resource+pair+links+"fn f%d(var p:P,x:R,y:R){let v=x;p.a=v;}" % length
    for target in ("p.a=v;", "p.b=v;"):
        yield (resource+pair+"fn f(var p:P,x:R,y:R,c:bool){let v=x;"+target+"if c{g(p,x,y,false);}}"
               "fn g(var p:P,x:R,y:R,c:bool){let v=y;p.b=v;if c{f(p,x,y,false);}}")


def write_expectations():
    # A negative count requires an escaping local owner, including a
    # temporary publication that is overwritten before returning.
    counts = [1, 1, 2, 2, 0, 0, 1, 2, 1, -1, -1, -1, 1, -1, 1,
              1, -1, 1, -1, 2, -1, 2, 2, 2, 2]
    cases = list(write_cases())
    assert len(cases) == len(counts)
    expected = {b"PW02" + project({"main.cl": source})[4:]: count
                for source, count in zip(cases, counts)}
    # Rerun inference over a fixed typed graph. A 62-hop dependency
    # stabilizes in 64 rounds. The next two exhaust the outer budget.
    closure = [1, 4, 4, 1, 4, 3, 1, -1, -1, 8, 16, 32, 120, 124, 248, -2, -2, 12, 8]
    sources = list(forwarding_cases())
    assert len(closure) == len(sources)
    expected.update({b"PX02" + project({"main.cl": source})[4:]: count
                     for source, count in zip(sources, closure)})
    return expected


def task_sources():
    import lab
    for path in sorted((lab.REFERENCE / "performance").rglob("*.cl")):
        data = path.read_bytes()
        if any(s in data for s in (b"spawn(", b"yield_now", b"core.time")):
            yield path
    for name in ("clust_continuations", "clust_continuations_resources", "clust_async"):
        yield lab.REFERENCE / "examples" / name / "main.cl"


def task_cases():
    """Compare suspension, entry specialization, argument transfer and task consumption."""
    for text in (
        "fn f():async{yield_now();}", "fn f(){yield_now();}", "fn f(){yield_now(1);}",
        "fn f():async{sleep_millis(7);}", "fn f(){sleep_millis();}", "fn f(){sleep_millis(true);}",
        "fn f(){spawn(1);}", "fn f(){spawn();}", "fn f(){spawn(yield_now());}",
        "fn f(){spawn(missing());}", "fn f(){spawn(1,2);}", "fn f(){yield_now<i32>();}",
        "fn job():async i32{yield_now();return 5;}fn main():async i32{let t=spawn(job());return t.join();}",
        "fn job():async i32{sleep_millis(2);return 5;}fn f():async{let t=spawn(job());t.cancel();}",
        "fn job():i32{return 3;}fn f():async i32{return spawn(job()).join();}",
        "fn job(){}fn f():async{let t=spawn(job());t.join();}",
        "fn job(a:i32,b:bool):i32{if b{return a;}return 0;}fn f():async i32{return spawn(job(9,true)).join();}",
        "fn job<T>(a:T):T{return a;}fn f():async i32{return spawn(job(4)).join();}",
        "fn job(a:i32):i32{return a;}fn f():async i32{let t=spawn(job(2));return t.join()+t.join();}",
        "fn job(var a:i32):i32{a+=1;return a;}fn f():async i32{return spawn(job(3)).join();}",
        "fn f(t:Task<i32>):async i32{return t.join();}", "fn f(t:Task<i32>):async{t.cancel();}",
        "fn f(t:Task<i32>):async{t.foo();}", "fn f(t:Task<i32>):async{t.join(1);}",
        "fn f(var t:Task<i32>):async{t.cancel();}",
        "fn job():async i32{return 1;}fn f():async{let t=spawn(job());let v=t;v.cancel();}",
        "class A{new(){}}fn job(a:A):i32{return 1;}fn f():async i32{return spawn(job(A.new())).join();}",
        "class A{new(){}}fn job():A{return A.new();}fn f():async{let t=spawn(job());}",
        "fn f():async i32{let v=spawn(g());return v.join();}fn g():async i32{return 4;}",
        "fn yield_now():i32{return 1;}fn f():i32{return yield_now();}",
        "fn job(x:i32):async i32{yield_now();return x;}fn f():async{let a=spawn(job(1));let b=spawn(job(2));a.cancel();b.join();}",
    ):
        yield text



def shared_cases():
    for text in (
        "fn f(s:shared i32){s.edit(x=>{x+=1;});}",
        "fn f(s:shared bool):bool{return s.read(x=>x);}",
        "fn f():i32{let v=shared 1;v.edit(n=>{n=4;});return v.read(n=>n);}",
        "fn f():u64{let v=shared 1u64;v.edit(n=>{n+=1;});return v.read(n=>n);}",
        "fn f():bool{let v=shared false;v.edit(n=>{n=true;});return v.read(n=>n);}",
        "fn f():i32{let v=shared {ok:true,n:1};v.edit(x=>{x.n+=1;});return v.read(x=>x.n);}",
        "fn f(s:shared {a:i32,b:bool}){s.edit(x=>{x.a=1;x.b=true;});}",
        "fn f(s:shared i32){}fn main(){f(1);}",
        "fn f(s:shared u64){}fn main(){let v=shared 1;f(v);}",
        "fn f(s:shared {a:i32}){}fn main(){let v=shared {b:1};f(v);}",
        "fn inc(n:i32):i32{return n+1;}fn twice(n:i32):i32{return inc(inc(n));}"
        "fn main():i32{let n=shared 1;n.edit(v=>{v=twice(v);});return n.read(v=>inc(v));}",
        "fn job(s:shared i32):async i32{s.edit(n=>{n+=1;});return s.read(n=>n);}"
        "fn main():async i32{let s=shared 0;let a=spawn(job(s));return a.join();}",
    ):
        yield text
    for body in ("print(n);return n;", "return outer(n);", "loop {}", "return n+1;"):
        yield ("fn leaf(n:i32):i32{" + body + "}fn outer(n:i32):i32{return leaf(n);}"
               "fn main():i32{let n=shared 0;n.edit(v=>{v=outer(v);});return n.read(v=>v);}")



def constructor_owner_cases():
    item = "class Item{pub n:i32;new(n:i32){self.n=n;}}"
    types = item + "class Boxed{pub item:Item;new(item:Item){self.item=item;}}"
    wrap = "fn wrap(v:Item):Boxed{return Boxed.new(v);}"
    relay = "fn relay(v:Item):Boxed{return wrap(v);}"
    main = "fn main():i32{let b=relay(Item.new(17));return b.item.n;}"
    yield types + wrap + relay + main
    yield main + relay + wrap + types
    for params, args in (("keep:Item,read:Item", "keep,read"), ("read:Item,keep:Item", "read,keep")):
        yield (types + "class Pair{pub item:Item;pub n:i32;new(" + params + "){self.n=read.n;self.item=keep;}}"
               + "fn make(keep:Item,read:Item):Pair{return Pair.new(" + args + ");}"
               + "fn main():i32{let a=Item.new(2);let alias=a;let b=make(Item.new(7),alias);return b.item.n+b.n+a.n;}")
    for expr in ("Boxed.new(alias)", "wrap(alias)"):
        yield types + wrap + "fn main():i32{let a=Item.new(2);let alias=a;let b=" + expr + ";return b.item.n;}"
    yield types + "fn wrap(var item:Item):Boxed{return Boxed.new(item);}"
    yield (item + "class Holder<T>{pub value:T;new(v:T){self.value=v;}}"
           + "fn wrap<T>(v:T):Holder<T>{return Holder<T>.new(v);}"
           + "fn main():i32{let b=wrap(Item.new(23));return b.value.n;}")


def storage_cases():
    """Exercise view loads, owner moves, replacement and parameter mode retries."""
    for action in ("if c {let x=v.0;v.0=E.A;}", "while c {let x=v.0;v.0=E.A;}"):
        yield "enum E{A,B}fn f(a:E,b:E,c:bool):(E,E){var v=(a,b);" + action + "return (v.0,v.1);}"
    for a in ("a", "E.A"):
        for b in ("b", "E.B"):
            for value in ("a", "b", "E.A"):
                for read in ("", "let x=v.0;", "let x=v.1;"):
                    yield (f"enum E{{A,B}}fn f(a:E,b:E):(E,E){{var v=({a},{b});"
                           f"{read}v.0={value};return v;}}")
    for action in (
        "if c {let x=(v.0,E.A);}", "while c {let x=(v.0,E.A);}",
        "if c {let x=(v.0,E.A);v.0=E.A;}", "if c {let x=(v.1,E.A);}",
        "if c {let x=(v.1,E.A);return x;}", "let x=(v.0,E.B);v.1=E.A;",
        "let x=(v.0,E.B);v.0=E.A;", "let x=(v.0,E.B);if c {v.0=E.A;}else{v.0=E.B;}",
        "let x=(v.0,E.B);if c {v.0=E.A;}",
    ):
        yield "enum E{A,B}fn f(c:bool):(E,E){var v=(E.A,E.B);" + action + "return (v.0,v.1);}"
    for action in ("let x=(v.0,E.B);", "let x=(v.1,E.B);", "let x=(v.0,v.1);"):
        for result in ("v.0", "v.1", "x.0", "x.1"):
            yield "enum E{A,B}fn f():E{let v=(E.A,E.B);" + action + "return " + result + ";}"


# Keep the original module, visibility and intrinsic probes on version 01.
FLOW = {b"PM02": "raw_mir", b"PN02": "mir", b"PV02": "live", b"PI02": "initialization",
        b"PO02": "result_views", b"PS02": "result_storage", b"PW02": "storage_writes",
        b"PX02": "propagated_writes"}


def result_cases():
    """Exercise direct, recursive, projected and locally escaping returned loans."""
    for item in (
        "fn f(a:E):E{return a;}",
        "fn f(var a:E):E{return a;}",
        "fn f(a:E,b:E,c:bool):E{if c{return a;}return b;}",
        "fn f(a:E,b:E,c:bool):E{if c{return a;}return E.A;}",
        "fn f(c:bool):E{let x=E.A;let y=x;return y;}",
        "fn f(a:(E,E)):E{return a.0;}",
        "fn f(a:(E,E),c:bool):E{if c{return a.1;}return a.0;}",
        "fn f(a:{E;2},i:usize):E{return a[i];}",
        "fn f(a:{E;2}):E{return a[1];}",
        "fn f(a:E,c:bool):E{if c{return a;}return f(a,true);}",
        "fn f(a:E,c:bool):E{if c{return a;}return g(a);}fn g(a:E):E{return f(a,true);}",
        "fn id(a:E):E{return a;}fn f(a:E):E{return id(id(a));}",
        "fn id(a:E):E{return a;}fn f():E{let x=E.A;return id(x);}",
        "fn id(a:E):E{return a;}fn f():E{return id(E.A);}",
        "fn first(a:(E,E)):E{return a.0;}fn f(a:(E,E)):E{return first(a);}",
        "fn f(a:E,b:E):E{let v=(a,b);let x=v.1;return x;}",
        "fn f(a:E,b:E):E{let x=a;let v=(x,b);return v.0;}",
        "class C{pub e:E;new(){self.e=E.A;}}fn f(c:C):E{return c.e;}",
        "class C{pub e:E;new(){self.e=E.A;}}fn f(var c:C):E{return c.e;}",
        "fn f(a:E,b:E):(E,E){let x=a;return (x,b);}",
        "fn f(a:E,b:E):(E,E){let x=b;return (a,x);}",
        "fn f(a:E,b:E):(E,E){let x=a;let y=b;return (x,y);}",
        "fn f(a:E,b:E):(E,E){let x=a;return (x,x);}",
        "fn f(a:E):((E,E),E){let x=a;return ((x,E.A),E.B);}",
        "fn f():(E,E){let v=E.A;let x=v;return (E.B,x);}",
        "fn f(a:E,b:E,c:bool):E{let x=a;let y=b;let v=(x,y);if c{return v.0;}return v.1;}",
        "fn f(a:E,b:E):E{let x=a;let v=(x,b);let q=v;return q.0;}",
        "fn f(a:E,b:E):(E,E){let x=a;let y=b;var v=(x,b);v.0=y;return v;}",
        "fn f(a:E,b:E):E{let x=a;let y=b;var v=(x,b);v.0=y;return v.0;}",
    ):
        yield "enum E{A,B}" + item
    for n in (600, 1024):
        chain = "".join(f"fn v{i}(a:E):E{{return v{i+1}(a);}}" for i in range(n))
        yield "enum E{A,B}" + chain + f"fn v{n}(a:E):E{{return a;}}"



def refinement_cases():
    """Check lexical promotion and inferred bounds across an audit retry."""
    yield "fn bump(var n: i32) { n += 1; } fn main(): i32 { let x = 1; var x; bump(x); return x; }"
    yield ("class C { pub v: i32; new(v: i32) { self.v = v; } } "
           "fn f(c: C): i32 { var c; c.v += 1; return c.v; } "
           "fn main(): i32 { let c = C.new(1); return f(c); }")
    yield "fn main(){var missing;}"
    yield "fn f(x:i32){var x;}"
    yield "fn main(){let a=1;var a;var a;a+=1;}"
    yield "fn main(){let a=1;if true{var a;a+=1;}a+=1;}"
    yield "fn main(){let a=1;var a;if true{var a;a+=1;}a+=1;}"
    yield "fn main(){let a=1;if true{var a;let a=2;a+=1;}}"
    yield "class A{pub x:i32;new(){self.x=0;}} fn main(){let a=A.new();var a;a.x=1;}"
    yield "fn accept<T: Clone>(x: T) {} fn main() { accept([1, 2]); }"
    for claim in ("Clone", "Copy"):
        for argument in ("1", "[1,2]"):
            yield "fn f<T:"+claim+">(x:T){}fn use_it(){f("+argument+");}"
    yield ("interface Read {read(self):i32;}\n"
           "class Item: Read {new() {} pub read(self):i32 {return 7;}}\n"
           "fn relay(value:Read,n:i32):Read {let alias=value;return if n==0 {alias} else {relay(alias,n-1)};}\n"
           "fn main():i32 {let item=Item.new();return relay(item,3).read();}")
    for bound in ("Read", "Write"):
        yield ("interface Read{read(self):i32;}interface Write{write(self):i32;}"
               "class Item:Read,Write{new(){}pub read(self):i32{return 7;}pub write(self):i32{return 8;}}"
               "fn inner<T:Read>(v:T):i32{return v.read();}"
               "fn outer<T:"+bound+">(v:T):i32{return inner(v);}"
               "fn main():i32{return outer(Item.new());}")
    result = (Path(__file__).parent / "fixtures/owned-return.cl").read_text()
    for prefix in ("", "[Copy] "):
        yield prefix + result


def conflict_expectations():
    """Pair each program with the expected number of E0381 diagnostics."""
    item = "class C{pub x:i32;pub y:i32;new(){self.x=1;self.y=2;}}"
    for binding in ("let", "var"):
        exclusive = int(binding == "var")
        for statement, count in (
            ("a.x=9;return b.x;", 1), ("a=C.new();return b.x;", 1),
            ("a.x+=1;return b.x;", 1 + exclusive), ("return a.x+b.x;", exclusive),
            ("return b.x+a.x;", 0), ("let v=b.x;a.x=1;return v;", 0),
            ("let d=b;a.x=9;return d.x;", 1), ("let v=a.x;return b.x;", exclusive),
        ):
            yield item + "fn main():i32{var a=C.new();" + binding + " b=a;" + statement + "}", count
    both = "fn both(var a:i32,var b:i32){a+=1;b+=1;}"
    yield both + "fn test(){var x=0;both(x,x);}", 1
    for binding in ("let", "var"):
        for statement, count in (
            ("r[0][0]=42;return t[0];", 1), ("r[1][0]=42;return t[0];", 0),
            ("return r[0][1]+t[0];", int(binding == "var")),
            ("r={{0,0},{1,1}};return t[0];", 1), ("return t[0]+r[0][1];", 0),
            ("let a=t;r[0][1]=9;return a[1];", 1),
        ):
            yield "fn f():i32{var r={{1,2},{3,4}};" + binding + " t=r[0];" + statement + "}", count
    for field in ("x", "y"):
        yield item + both + "fn f(){var v=C.new();both(v.x,v." + field + ");}", int(field == "x")
    for prefix, left, right, count in (
        ("", "i", "i", 1), ("", "i", "j", 0), ("", "i", "0", 0), ("", "i", "i+1", 0),
        ("", "i", "i+0", 1), ("", "i+1", "i+1", 1), ("let k:usize=0;", "k", "0", 1),
        ("let k:usize=1;", "0", "k", 0), ("let k=i;", "i", "k", 1), ("let k=i+1;", "i+1", "k", 1),
        ("", "i", "i-1", 0), ("", "i+1", "i-1", 0), ("", "i", "i+1-1", 1), ("", "i+0", "i", 1),
        ("", "i+1", "i+2", 0), ("", "i+1", "i+1+0", 1),
    ):
        yield (both + "fn f(i:usize,j:usize){var v={1,2};" + prefix +
               "both(v[" + left + "],v[" + right + "]);}"), count
    for statement, count in (
        ("let t=b[0];b[0][0]=4;return t[1];", 1), ("let t=b[0];b[1][0]=4;return t[1];", 0),
        ("let t=b[0];r[0][1]=9;return t[0];", 1), ("let t=b[0];r[1][1]=9;return t[0];", 0),
        ("b[0][0]=b[0][1];return b[0][0];", 0), ("b[0][0]+=b[1][1];return b[0][0];", 0),
    ):
        yield "fn f():i32{var r={{1,2},{3,4}};var b=r;" + statement + "}", count


def conflict_cases():
    for source, _ in conflict_expectations():
        yield source


def returned_cases():
    """Trace a single returned loan, argument permutations and nested field projections."""
    item = "class C{pub x:i32;pub y:i32;new(){self.x=1;self.y=2;}}"
    for prefix in ("", "var "):
        for call in ("id(a)", "id(id(a))"):
            for statement, code in (
                ("a.x=9;return b.x;", "E0381"), ("a=C.new();return b.x;", "E0381"),
                ("let v=b.x;a.x=1;return v;", ""), ("return a.x+b.x;", ""),
                ("let d=b;a.x=9;return d.x;", "E0381"),
            ):
                source = (item + "fn id(" + prefix + "v:C):C{return v;}"
                          "fn f():i32{var a=C.new();let b=" + call + ";" + statement + "}")
                yield source, "E0317" if prefix and call == "id(id(a))" else code
    for target in ("u", "v"):
        for edit in ("a", "b"):
            yield (item + "fn select(u:C,v:C):C{return " + target + ";}"
                   "fn f():i32{var a=C.new();var b=C.new();let c=select(a,b);" +
                   edit + ".x=8;return c.x;}"), "E0381" if (target,edit) in (("u","a"),("v","b")) else ""
    pair = "class Pair{pub a:C;pub b:C;new(){self.a=C.new();self.b=C.new();}}"
    for field in ("a", "b"):
        for edit in ("a", "b"):
            for call in ("get(pair)", "id(get(pair))"):
                yield (item + pair + "fn id(v:C):C{return v;}fn get(p:Pair):C{return p." + field + ";}"
                       "fn f():i32{var pair=Pair.new();let c=" + call + ";pair." + edit +
                       ".x=8;return c.x;}"), "E0381" if field == edit else ""
    for field in ("0", "1"):
        for statement in (
            "r[0][0]=42;return t[0];", "r[1][0]=42;return t[0];", "let v=t[0];r[0][0]=1;return v;",
        ):
            yield ("fn get(a:{{i32;2};2}):{i32;2}{return a[" + field + "];}"
                   "fn f():i32{var r={{1,2},{3,4}};let t=get(r);" + statement + "}"), ""


def joined_cases():
    """Expected E0381 counts for replacements, reads, reborrows and cycles."""
    item = "class C{pub x:i32;new(){self.x=0;}}"
    start = item + "fn f(k:bool):i32{var a=C.new();var b=C.new();var c=C.new();var r=a;"
    branches = (
        "if k{r=b;}", "if k{r=b;}else{r=c;}", "while k{r=b;}", "if k{r=b;return 0;}",
        "r=b;", "if true{r=b;}", "if false{r=b;}", "if k{r=b;}r=c;", "while k{r=b;r=c;}",
    )
    for suffix, counts in (
        ("a.x=1;return r.x;",         (2, 1, 2, 1, 0, 0, 1, 0, 2)),
        ("b.x=1;return r.x;",         (2, 2, 2, 0, 1, 1, 0, 0, 1)),
        ("c.x=1;return r.x;",         (1, 2, 1, 0, 0, 0, 0, 1, 2)),
        ("let q=a.x;return r.x;",     (2, 1, 2, 1, 0, 0, 1, 0, 2)),
        ("r.x=3;return r.x;",         (2, 2, 2, 0, 0, 0, 0, 0, 2)),
        ("a.x+=1;return r.x;",        (3, 1, 3, 2, 0, 0, 2, 0, 3)),
        ("let s=r;a.x=1;return s.x;", (2, 1, 2, 1, 0, 0, 1, 0, 2)),
    ):
        assert len(branches) == len(counts)
        for branch, count in zip(branches, counts):
            yield start + branch + suffix + "}", count
    start = item + "fn f(k:bool):i32{var a=C.new();var b=C.new();var r=a;"
    for statement, count in (
        ("while k{a.x=1;r=b;}return r.x;", 1),
        ("while k{b.x=1;let q=r.x;r=b;}return r.x;", 3),
        ("while k{let q=r.x;b.x=1;r=b;}return r.x;", 2),
        ("while k{let q=r.x;r=b;b.x=1;}return r.x;", 3),
        ("while k{r=r;}return r.x;", 3),
        ("while k{var t=r;r=t;}return r.x;", 5),
        ("while k{var c=C.new();r=c;}return r.x;", 2),
        ("if k{var c=C.new();r=c;}return r.x;", 2),
        ("if k{var c=C.new();r=c;r=a;}return r.x;", 1),
        ("if k{var c=C.new();r=c;return r.x;}return r.x;", 0),
        ("var t=r;while k{r=t;t=r;}return r.x;", 4),
        ("while k{r=b;}let s=r;a.x=1;return s.x;", 2),
        ("let s=r;r=b;a.x=1;return s.x;", 1),
        ("var s=r;r=b;s.x=1;return r.x;", 0),
    ):
        yield start + statement + "}", count
    select = (item + "fn pass(a:C):C{return a;}fn pick(a:C,b:C,k:bool):C{if k{return a;}return b;}"
              "fn f(k:bool):i32{var a=C.new();var b=C.new();var c=C.new();let r=")
    for root in ("a", "b", "c"):
        for call, aliases in (("pick(a,b,k)", "ab"), ("pick(b,a,k)", "ab"),
                              ("pick(a,a,k)", "a"), ("pass(pick(a,b,k))", "ab")):
            yield select + call + ";" + root + ".x=1;return r.x;}", int(root in aliases)


def stored_cases():
    """Track stored and returned descriptors separately from their wrappers."""
    item = "class C{pub x:i32;new(){self.x=0;}}"
    start = "fn f(k:bool):i32{var a=C.new();var b=C.new();var d=C.new();"
    for make, field, stored in (
        ("var v=(a,b);", "v.0", False), ("let z=a;var v=(z,b);", "v.0", True),
        ("var v={a,b};", "v[0]", False), ("let z=a;var v={z,b};", "v[0]", True),
        ("var v=((a,b),C.new());", "(v.0).0", False), ("let z=a;var v=((z,b),C.new());", "(v.0).0", True),
    ):
        for edit, count in (
            ("a.x=1;return $.x;", stored), ("let x=$;a.x=1;return x.x;", stored),
            ("let x=$;b.x=1;return x.x;", 0), ("let x=$;$=d;return x.x;", not stored),
            ("$=d;a.x=1;return $.x;", 0), ("$=d;d.x=1;return $.x;", stored),
            ("if k{$=d;}a.x=1;return $.x;", stored), ("a.x=1;return 0;", 0),
        ):
            yield item + start + make + edit.replace("$", field) + "}", int(count)
    wrap = "fn wrap(a:C,b:C):(C,C){let z=a;let w=b;return (z,w);}"
    for edit, count in (
        ("a.x=1;return v.0.x;", 1), ("let x=v.0;a.x=1;return x.x;", 1),
        ("b.x=1;return v.0.x;", 1), ("a.x=1;return 0;", 0),
    ):
        yield item + wrap + start + "let v=wrap(a,b);" + edit + "}", count


def indirect_cases():
    """A uniquely resolved function value has the same result loans as a direct call."""
    start = ("class C{pub x:i32;new(){self.x=0;}}fn id(c:C):C{return c;}"
             "fn apply(h:(C)=>C,c:C):C{return h(c);}fn f(k:bool):i32{var a=C.new();var b=C.new();")
    for call, aliases in (
        ("let f=id;let q=f(a);", True), ("let f=if k{id}else{id};let q=f(a);", True),
        ("let q=apply(id,a);", True), ("let q=apply(id,id(a));", True), ("let q=apply(id,b);", False),
    ):
        for edit in ("a.x=1;", ""):
            yield start + call + edit + "return q.x;}", int(aliases and bool(edit))


def joined_callable_cases():
    """Unions of borrowed results must cover all reachable arguments."""
    start = ("class C{pub x:i32;new(){self.x=0;}}fn first(a:C,b:C):C{return a;}"
             "fn last(a:C,b:C):C{return b;}fn f(k:bool):i32{var a=C.new();var b=C.new();")
    for choose in (
        "let h=if k{first}else{last};", "let h=if k{last}else{first};",
        "var h=first;if k{h=last;}", "var h=last;while k{h=first;}", "var h=first;h=last;",
        "let g=if k{last}else{first};let h=g;", "var h=first;let g=last;if k{h=g;}",
        "let h=if k{first}else{if k{last}else{first}};",
    ):
        for tail, count in (("a.x=1;return y.x;", 1), ("b.x=1;return y.x;", 1),
                            ("return y.x;", 0), ("let n=y.x;a.x=1;b.x=1;return n;", 0)):
            yield start + choose + "let y=h(a,b);" + tail + "}", count
    for padding in ("", " " * 60):
        start = (padding + "class C{pub x:i32;new(){self.x=0;}}fn a(x:C,y:C,z:C):C{return x;}"
                 "fn b(x:C,y:C,z:C):C{return y;}fn c(x:C,y:C,z:C):C{return z;}"
                 "fn f(k:bool,j:bool):i32{var x=C.new();var y=C.new();var z=C.new();"
                 "let h=if k{c}else{if j{b}else{a}};let v=h(x,y,z);")
        for edit in ("x.x=1;", "y.x=1;", "z.x=1;", ""):
            yield start + edit + "return v.x;}", int(bool(edit))

    start = ("class C{pub x:i32;new(){self.x=0;}}fn first(a:C,b:C):C{return a;}"
             "fn last(a:C,b:C):C{return b;}fn apply(h:(C,C)=>C,a:C,b:C):C{return h(a,b);}"
             "fn f(k:bool):i32{var a=C.new();var b=C.new();")
    for binding in (
        "var h=first;let y=h(a,b);h=last;",
        "var h=first;let g=h;h=last;let y=g(a,b);",
        "let h=if k{first}else{last};let y=h(b,a);",
        "let h=if k{first}else{last};let y=apply(h,a,b);",
        "let y=apply(if k{first}else{last},a,b);",
        "var h=last;let y=apply(h,a,b);if k{h=first;}",
        "let h=if k{first}else{last};let y=h(a,a);",
        "var h=first;while k{let z=h(a,b);b.x=1;let u=z.x;h=last;}let y=h(a,b);",
    ):
        for edit in ("a.x=1;", "b.x=1;", ""):
            count = int("while" in binding) + int(bool(edit) and not ("h(a,a)" in binding and edit == "b.x=1;"))
            yield start + binding + edit + "return y.x;}", count


def destructor_cases():
    """Paired wrappers with and without a destructor reading their borrowed field."""
    start = "class C{pub x:i32;new(){self.x=0;}}class Box{pub c:C;new(x:C){let z=x;self.c=z;}"
    body = "}fn f(k:bool):i32{var a=C.new();let z=a;var v=Box.new(z);"
    for cleanup in ("drop(){let n=self.c.x;}", ""):
        for edit, reads, plain in (
            ("return 0;", 0, 0), ("a.x=1;return 0;", 1, 0), ("a.x=1;return v.c.x;", 1, 1),
            ("let b=C.new();let y=b;v.c=y;return 0;", 2, 0),
            ("if k{let b=C.new();let y=b;v.c=y;}return 0;", 3, 0),
            ("var b=C.new();let y=b;v=Box.new(y);return 0;", 0, 0),
            ("v=Box.new(z);return 0;", 0, 0),
            ("var b=C.new();let y=b;v.c=y;b.x=3;return 0;", 3, 0),
        ):
            yield start + cleanup + body + edit + "}", reads if cleanup else plain


def provenance_cases():
    yield from joined_cases()
    yield from stored_cases()
    yield from indirect_cases()
    yield from joined_callable_cases()
    yield from destructor_cases()


def loan_cases():
    """Cover overlapping dynamic indices, distinct constants and last uses."""
    for lhs, rhs in (("i", "j"), ("0", "0"), ("0", "1"), ("i", "0")):
        for later in (True, False):
            use = "both(rows[" + rhs + "],t);" if later else "t[0]=1;rows[" + rhs + "][0]=2;"
            yield ("fn both(var a:{i32;2},var b:{i32;2}){a[0]=1;b[0]=2;}"
                   "fn f(i:usize,j:usize){var rows={{1,2},{3,4}};var t=rows[" + lhs + "];" + use + "}")
    yield "fn leaf():async i32{yield_now();return 1;}fn caller():i32{return leaf();}"
    yield "fn leaf():async i32{yield_now();return 1;}fn caller():async i32{return leaf();}"


def projected_calls():
    """A borrowed projection must not schedule an extra temporary destructor."""
    for call in ("rows[0]", "first(rows)", "id(first(rows))"):
        yield ("fn size(rows:Array<Row>):usize{return " + call + ".cells.len();}"
               "fn allocate(){let other:Array<u32>=[];}"
               "class Row{pub cells:Array<i32>;new(a:Array<i32>){self.cells=a;}}"
               "fn first(rows:Array<Row>):Row{return rows[0];}"
               "fn id(row:Row):Row{return row;}")
    for call in ("pick(rows)", "pick(pick(rows))"):
        yield ("fn f(rows:Array<i32>):usize{return " + call + ".len();}"
               "fn pick(rows:Array<i32>):Array<i32>{return rows;}")


def feedback_inputs():
    from native import snippets
    for data in body_cases():
        yield b"PF02" + data[4:]
    for source in snippets():
        if "fn " in source and "{" in source and "->" not in source:
            yield b"PF02" + project({"main.cl": source})[4:]
    for source in (*result_cases(), *constructor_owner_cases(), *task_cases(),
                   *shared_cases(), *callable_cases(), *loan_cases(), *projected_calls()):
        yield b"PF02" + project({"main.cl": source})[4:]
    for path in (*task_sources(), *dispatch_sources()):
        yield b"PF02" + project({"main.cl": path.read_bytes()})[4:]


def feedback_cases():
    """Compare each unique input once against the integrated checker."""
    yield from dict.fromkeys(feedback_inputs())


def feedback_expectations():
    """Pin both diagnostics and publication counts independently of the oracle."""
    def frame(source):
        return b"PF02" + project({"main.cl": source})[4:]

    def expected(count):
        return {-1: ["E0396"], -2: ["E0395"]}.get(count, count)

    checks = {b"PF02" + data[4:]: expected(count)
              for data, count in write_expectations().items() if data.startswith(b"PW02")}
    # The layout and ownership passes share the outer budget with write
    # propagation. The 30-hop chain succeeds but the 31-hop chain runs out.
    publication = [3, 4, 4, 3, 4, 3, -1, -1, -1, 8, 16, 32, 120, -2, -2, -2, -2, 8, 8]
    sources = list(forwarding_cases())
    assert len(publication) == len(sources)
    checks.update({frame(s): expected(c) for s, c in zip(sources, publication)})
    loans = [["E0381"], 0, ["E0381", "E0381"], 0, 0, 0, ["E0381"], 0, ["E0950"], 0]
    sources = list(loan_cases())
    assert len(sources) == len(loans)
    checks.update({frame(s): c for s, c in zip(sources, loans)})
    checks.update({frame(s): 0 for s in projected_calls()})
    refinements = [0, ["E0317"], ["E0317"], ["E0317"], 0, ["E0317"], 0, ["E0317"], 0,
                   ["E0373"], 0, ["E0373"], 0, 0, 0, 0, ["E0373"], 0, 0]
    sources = list(refinement_cases())
    assert len(sources) == len(refinements)
    checks.update({frame(s): c for s, c in zip(sources, refinements)})
    checks.update({frame(s): ["E0381"] * c if c else 0 for s, c in conflict_expectations()})
    checks.update({frame(s): [code] if code else 0 for s, code in returned_cases()})
    checks.update({frame(s): ["E0381"] * c if c else 0 for s, c in provenance_cases()})
    # Two distinct receiver layouts publish constructor writes.
    checks.update({frame(s): 2 for s, c in destructor_cases() if c == 0})
    checks.update({frame(s): [code] if code else 0 for s, code in check_cases()})
    tasks = list(task_cases())
    checks[frame(tasks[1])] = ["E0950"]
    checks[frame(tasks[18])] = ["E0384"]
    task_copy = next(p for p in task_sources() if p.name == "tasks_copy.cl")
    checks[frame(task_copy.read_bytes())] = ["E0381"]
    return checks


def flow_cases():
    """Check all eight graph views of each provisional body."""
    for data in body_cases():
        for header in FLOW:
            yield header + data[4:]
    for source in result_cases():
        data = project({"main.cl": source})[4:]
        for header in (b"PO02", b"PS02", b"PW02"):
            yield header + data


def compiler_cases():
    """Run the actual compiler and file driver through provisional MIR."""
    root = Path(__file__).resolve().parent / "clust"
    sources = {p.name: p.read_bytes() for p in sorted(root.glob("*.cl"))}
    for entry in ("main.cl", "driver.cl"):
        files = {entry: sources[entry], **sources}
        data = project(files)[2:]
        yield b"PG" + data, entry
        yield b"PY" + data, entry
        for header in (*FLOW, b"PF02"):
            yield header + data[2:], entry
