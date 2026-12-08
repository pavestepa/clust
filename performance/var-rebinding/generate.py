#!/usr/bin/env python3
"""Generate the var-rebinding micro-benchmarks (Clust and Rust pairs).

Run from this directory: python3 generate.py
Every Clust program and its Rust equivalent compute the same checksum and
return it modulo 251 as the exit status.
"""
import pathlib

N = 1024
ROUNDS = 400_000
values = ", ".join(str(i % 7 + 1) for i in range(N))
here = pathlib.Path(__file__).parent
files = {}

# A. Summing a large value array through a parameter.
sum_body = """    var t: i64 = 0;
    var i: usize = 0;
    while i < {N} {{ t += xs[i]; i += 1; }}
    return t;"""
for name, param in [("readonly", "xs: {i64; %d}" % N), ("var", "var xs: {i64; %d}" % N)]:
    files[f"array_sum_{name}.cl"] = f"""fn sum({param}): i64 {{
{sum_body.format(N=N)}
}}

fn main(): i32 {{
    var a: {{i64; {N}}} = {{{values}}};
    var total: i64 = 0;
    var r: usize = 0;
    while r < {ROUNDS} {{
        total += sum(a);
        a[r % {N}] += 1;
        r += 1;
    }}
    return (total % 251) as i32;
}}
"""
files["array_sum_class.cl"] = f"""class Buffer {{
    pub xs: {{i64; {N}}}
    new(xs: {{i64; {N}}}) {{ self.xs = xs; }}
}}

fn sum(b: Buffer): i64 {{
    var t: i64 = 0;
    var i: usize = 0;
    while i < {N} {{ t += b.xs[i]; i += 1; }}
    return t;
}}

fn main(): i32 {{
    var b = Buffer.new({{{values}}});
    var total: i64 = 0;
    var r: usize = 0;
    while r < {ROUNDS} {{
        total += sum(b);
        b.xs[r % {N}] += 1;
        r += 1;
    }}
    return (total % 251) as i32;
}}
"""
for name, param, arg in [("value", f"xs: [i64; {N}]", "a"), ("ref", f"xs: &[i64; {N}]", "&a"), ("mut", f"xs: &mut [i64; {N}]", "&mut a")]:
    files[f"array_sum_{name}.rs"] = f"""fn sum({param}) -> i64 {{
    let mut t: i64 = 0;
    let mut i = 0;
    while i < {N} {{ t = t.wrapping_add(xs[i]); i += 1; }}
    t
}}

fn main() {{
    let mut a: [i64; {N}] = [{values}];
    let mut total: i64 = 0;
    let mut r = 0usize;
    while r < {ROUNDS} {{
        total = total.wrapping_add(sum({arg}));
        a[r % {N}] += 1;
        r += 1;
    }}
    std::process::exit((total % 251) as i32);
}}
"""

# B. y += k * x over two arrays: the aliasing-sensitive case.
AX = 400_000
for name, xparam in [("readonly", "x: {i64; %d}" % N), ("var", "var x: {i64; %d}" % N)]:
    files[f"axpy_{name}.cl"] = f"""fn axpy(var y: {{i64; {N}}}, {xparam}, k: i64) {{
    var i: usize = 0;
    while i < {N} {{ y[i] += k * x[i]; i += 1; }}
}}

fn main(): i32 {{
    var y: {{i64; {N}}} = {{{values}}};
    var x: {{i64; {N}}} = {{{values}}};
    var r: usize = 0;
    while r < {AX} {{
        axpy(y, x, (r % 3) as i64);
        x[r % {N}] += 1;
        r += 1;
    }}
    return ((y[0] + y[{N - 1}]) % 251) as i32;
}}
"""
for name, xparam, xarg in [("ref", f"x: &[i64; {N}]", "&x"), ("value", f"x: [i64; {N}]", "x")]:
    files[f"axpy_{name}.rs"] = f"""fn axpy(y: &mut [i64; {N}], {xparam}, k: i64) {{
    let mut i = 0;
    while i < {N} {{ y[i] = y[i].wrapping_add(k.wrapping_mul(x[i])); i += 1; }}
}}

fn main() {{
    let mut y: [i64; {N}] = [{values}];
    let mut x: [i64; {N}] = [{values}];
    let mut r = 0usize;
    while r < {AX} {{
        axpy(&mut y, {xarg}, (r % 3) as i64);
        x[r % {N}] += 1;
        r += 1;
    }}
    std::process::exit((y[0].wrapping_add(y[{N - 1}]) % 251) as i32);
}}
"""

# C. A scalar parameter changed inside the callee.
SC = 3_000_000
steps = """    var s: u32 = 0;
    while {v} != 1 {{
        if {v} % 2 == 0 {{ {v} = {v} / 2; }} else {{ {v} = 3 * {v} + 1; }}
        s += 1;
    }}
    return s;"""
files["scalar_promote.cl"] = f"""fn steps(n: u64): u32 {{
    var n;
{steps.format(v="n")}
}}

fn main(): i32 {{
    var best: u32 = 0;
    var i: u64 = 1;
    while i < {SC} {{
        let s = steps(i);
        if s > best {{ best = s; }}
        i += 1;
    }}
    return (best % 251) as i32;
}}
"""
files["scalar_shadow.cl"] = f"""fn steps(n: u64): u32 {{
    var m = n;
{steps.format(v="m")}
}}

fn main(): i32 {{
    var best: u32 = 0;
    var i: u64 = 1;
    while i < {SC} {{
        let s = steps(i);
        if s > best {{ best = s; }}
        i += 1;
    }}
    return (best % 251) as i32;
}}
"""
files["scalar_writeback.cl"] = f"""fn steps(var n: u64): u32 {{
{steps.format(v="n")}
}}

fn main(): i32 {{
    var best: u32 = 0;
    var i: u64 = 1;
    while i < {SC} {{
        var t = i;
        let s = steps(t);
        if s > best {{ best = s; }}
        i += 1;
    }}
    return (best % 251) as i32;
}}
"""
rsteps = """    let mut s: u32 = 0;
    while {v} != 1 {{
        if {v} % 2 == 0 {{ {v} /= 2; }} else {{ {v} = 3 * {v} + 1; }}
        s += 1;
    }}
    s"""
files["scalar_value.rs"] = f"""fn steps(mut n: u64) -> u32 {{
{rsteps.format(v="n")}
}}

fn main() {{
    let mut best = 0u32;
    let mut i = 1u64;
    while i < {SC} {{
        let s = steps(i);
        if s > best {{ best = s; }}
        i += 1;
    }}
    std::process::exit((best % 251) as i32);
}}
"""
files["scalar_mut.rs"] = f"""fn steps(n: &mut u64) -> u32 {{
{rsteps.format(v="*n")}
}}

fn main() {{
    let mut best = 0u32;
    let mut i = 1u64;
    while i < {SC} {{
        let mut t = i;
        let s = steps(&mut t);
        if s > best {{ best = s; }}
        i += 1;
    }}
    std::process::exit((best % 251) as i32);
}}
"""

# D. Class field updates through a rebound alias.
CL = 200_000_000
point = """class Point {
    pub x: i64
    pub y: i64
    new(x: i64, y: i64) { self.x = x; self.y = y; }
}
"""
files["class_alias_rebind.cl"] = point + f"""
fn main(): i32 {{
    var p = Point.new(1, 2);
    var q = Point.new(3, 4);
    var i: i64 = 0;
    while i < {CL} {{
        var alias = p;
        alias.x += i;
        alias = q;
        alias.y ^= alias.x + i;
        i += 1;
    }}
    return ((p.x ^ q.y) % 251) as i32;
}}
"""
files["class_alias_direct.cl"] = point + f"""
fn main(): i32 {{
    var p = Point.new(1, 2);
    var q = Point.new(3, 4);
    var i: i64 = 0;
    while i < {CL} {{
        p.x += i;
        q.y ^= q.x + i;
        i += 1;
    }}
    return ((p.x ^ q.y) % 251) as i32;
}}
"""
files["class_alias.rs"] = f"""struct Point {{ x: i64, y: i64 }}

fn main() {{
    let mut p = Point {{ x: 1, y: 2 }};
    let mut q = Point {{ x: 3, y: 4 }};
    let mut i: i64 = 0;
    while i < {CL} {{
        let mut alias = &mut p;
        alias.x = alias.x.wrapping_add(i);
        alias = &mut q;
        alias.y ^= alias.x.wrapping_add(i);
        i += 1;
    }}
    std::process::exit(((p.x ^ q.y) % 251) as i32);
}}
"""

# E. Promoting a large read-only value parameter inside the callee.
promote_body = """    var t: i64 = 0;
    var i: usize = 0;
    while i < {N} {{ t += {v}[i]; i += 1; }}
    return t;"""
promote_main = f"""
fn main(): i32 {{
    var a: {{i64; {N}}} = {{{values}}};
    var total: i64 = 0;
    var r: usize = 0;
    while r < {ROUNDS} {{
        total += sum(a);
        a[r % {N}] += 1;
        r += 1;
    }}
    return (total % 251) as i32;
}}
"""
files["promote_param.cl"] = f"""fn sum(xs: {{i64; {N}}}): i64 {{
    var xs;
    xs[r0()] += 1;
{promote_body.format(N=N, v="xs")}
}}

fn r0(): usize {{ return 0; }}
""" + promote_main
files["promote_copy.cl"] = f"""fn sum(var xs: {{i64; {N}}}): i64 {{
    var c = xs;
    c[r0()] += 1;
{promote_body.format(N=N, v="c")}
}}

fn r0(): usize {{ return 0; }}
""" + promote_main
for name, head, arg in [("value", f"fn sum(mut xs: [i64; {N}]) -> i64 {{\n    xs[0] += 1;", "a"), ("ref", f"fn sum(xs: &[i64; {N}]) -> i64 {{\n    let mut xs = *xs;\n    xs[0] += 1;", "&a")]:
    files[f"promote_{name}.rs"] = head + f"""
    let mut t: i64 = 0;
    let mut i = 0;
    while i < {N} {{ t = t.wrapping_add(xs[i]); i += 1; }}
    t
}}

fn main() {{
    let mut a: [i64; {N}] = [{values}];
    let mut total: i64 = 0;
    let mut r = 0usize;
    while r < {ROUNDS} {{
        total = total.wrapping_add(sum({arg}));
        a[r % {N}] += 1;
        r += 1;
    }}
    std::process::exit((total % 251) as i32);
}}
"""

for name, text in files.items():
    (here / name).write_text(text)
print(len(files), "files")
