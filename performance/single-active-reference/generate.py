#!/usr/bin/env python3
"""Write the single-active-reference benchmarks.

Every Clust program has a Rust counterpart with the same exit code (the
checksum modulo 251). `*_direct.cl` programs pass two elements of one array
to two `var` parameters; they compile only with `CLUST_EXCLUSIVITY=check` or
`nocheck`. `*_copy.cl` and `*_index.cl` are the forms the current compiler
accepts.
"""
import pathlib

here = pathlib.Path(__file__).resolve().parent
N_ROWS = 64
ROW = 64
ROW_CALLS = 2_000_000
PAIR_LEN = 64
PAIR_CALLS = 50_000_000
ACCOUNTS = 64
ACCOUNT_CALLS = 50_000_000

def write(name, text):
    (here / name).write_text(text.lstrip())

# Large literals compile slowly (tracked in docs/native-compiler-checkpoints.md),
# so arrays start from small literals and are filled by loops.
zero_row = "{" + ", ".join("0" for _ in range(ROW)) + "}"
matrix = "{" + ", ".join("row" for _ in range(N_ROWS)) + "}"

MIX_CL = f"""
fn mix(var a: {{i64; {ROW}}}, var b: {{i64; {ROW}}}) {{
    var k: usize = 0;
    while k < {ROW} {{ a[k] = a[k] + b[k]; b[k] = b[k] ^ (a[k] >> 3); k += 1; }}
}}
"""

def rows_cl(call):
    return MIX_CL + f"""
fn main(): i32 {{
    let row: {{i64; {ROW}}} = {zero_row};
    var v: {{{{i64; {ROW}}}; {N_ROWS}}} = {matrix};
    var r: usize = 0;
    while r < {N_ROWS} {{ var c: usize = 0; while c < {ROW} {{ v[r][c] = (r * {ROW} + c) as i64; c += 1; }} r += 1; }}
    var n: usize = 0;
    while n < {ROW_CALLS} {{
        let i = (n * 7) % {N_ROWS};
        let j = (i + 1 + n % {N_ROWS - 1}) % {N_ROWS};
        {call}
        n += 1;
    }}
    var s: i64 = 0;
    r = 0;
    while r < {N_ROWS} {{ s = s ^ v[r][r]; r += 1; }}
    return (s % 251) as i32;
}}
"""

write("rows_direct.cl", rows_cl("mix(v[i], v[j]);"))
write("rows_copy.cl", rows_cl("var t = v[j]; mix(v[i], t); v[j] = t;"))

ROWS_RS = f"""
const ROW: usize = {ROW};
const N: usize = {N_ROWS};
#[inline]
fn mix(a: &mut [i64; ROW], b: &mut [i64; ROW]) {{
    for k in 0..ROW {{ a[k] = a[k].wrapping_add(b[k]); b[k] ^= a[k] >> 3; }}
}}
fn main() {{
    let mut v = [[0i64; ROW]; N];
    for r in 0..N {{ for c in 0..ROW {{ v[r][c] = (r * ROW + c) as i64; }} }}
    for n in 0..{ROW_CALLS}usize {{
        let i = (n * 7) % N;
        let j = (i + 1 + n % (N - 1)) % N;
        CALL
    }}
    let mut s = 0i64;
    for r in 0..N {{ s ^= v[r][r]; }}
    std::process::exit((s % 251) as i32);
}}
"""
write("rows_split.rs", ROWS_RS.replace("CALL", "let [a, b] = v.get_disjoint_mut([i, j]).unwrap(); mix(a, b);"))
write("rows_copy.rs", ROWS_RS.replace("CALL", "let mut t = v[j]; mix(&mut v[i], &mut t); v[j] = t;"))
write("rows_unchecked.rs", ROWS_RS.replace("CALL", "let p = v.as_mut_ptr(); unsafe { mix(&mut *p.add(i), &mut *p.add(j)); }"))

PAIRS_CL = f"""
fn bump(var a: i64, var b: i64) {{ a = a + (b >> 1); b = b ^ a; }}

fn main(): i32 {{
    var v: {{i64; {PAIR_LEN}}} = {{{", ".join(str(k) for k in range(PAIR_LEN))}}};
    var n: usize = 0;
    while n < {PAIR_CALLS} {{
        let i = (n * 7) % {PAIR_LEN};
        let j = (i + 1 + n % {PAIR_LEN - 1}) % {PAIR_LEN};
        CALL
        n += 1;
    }}
    var s: i64 = 0;
    var r: usize = 0;
    while r < {PAIR_LEN} {{ s = s ^ v[r]; r += 1; }}
    return (s % 251) as i32;
}}
"""
write("pairs_direct.cl", PAIRS_CL.replace("CALL", "bump(v[i], v[j]);"))
write("pairs_copy.cl", PAIRS_CL.replace("CALL", "var t = v[j]; bump(v[i], t); v[j] = t;"))
PAIRS_RS = f"""
const N: usize = {PAIR_LEN};
#[inline]
fn bump(a: &mut i64, b: &mut i64) {{ *a = a.wrapping_add(*b >> 1); *b ^= *a; }}
fn main() {{
    let mut v = [0i64; N];
    for k in 0..N {{ v[k] = k as i64; }}
    for n in 0..{PAIR_CALLS}usize {{
        let i = (n * 7) % N;
        let j = (i + 1 + n % (N - 1)) % N;
        CALL
    }}
    let mut s = 0i64;
    for r in 0..N {{ s ^= v[r]; }}
    std::process::exit((s % 251) as i32);
}}
"""
write("pairs_split.rs", PAIRS_RS.replace("CALL", "let [a, b] = v.get_disjoint_mut([i, j]).unwrap(); bump(a, b);"))
write("pairs_copy.rs", PAIRS_RS.replace("CALL", "let mut t = v[j]; bump(&mut v[i], &mut t); v[j] = t;"))

ACCOUNT_FIELDS = "pub balance: i64; pub ops: i64;"
def accounts_cl(extra_field, move_body, call, helper=""):
    accounts = ", ".join(f"Account.new({k})" for k in range(ACCOUNTS))
    return f"""
class Account {{ {ACCOUNT_FIELDS}{extra_field} new(b: i64) {{ self.balance = b; self.ops = 0;{" self.busy = false;" if extra_field else ""} }} }}

fn move_funds(var a: Account, var b: Account, amount: i64) {{
{move_body}
}}
{helper}
fn main(): i32 {{
    var xs = {{{accounts}}};
    var n: usize = 0;
    while n < {ACCOUNT_CALLS} {{
        let i = (n * 7) % {ACCOUNTS};
        let j = (i + 1 + n % {ACCOUNTS - 1}) % {ACCOUNTS};
        {call}
        n += 1;
    }}
    var s: i64 = 0;
    var r: usize = 0;
    while r < {ACCOUNTS} {{ s = s ^ (xs[r].balance + xs[r].ops); r += 1; }}
    return (s % 251) as i32;
}}
"""
MOVE = "    a.balance -= amount; b.balance += amount; a.ops += 1; b.ops += 1;"
write("accounts_direct.cl", accounts_cl("", MOVE, "move_funds(xs[i], xs[j], (n % 5) as i64);"))
INDEX_HELPER = f"""
fn move_at(var xs: {{Account; {ACCOUNTS}}}, i: usize, j: usize, amount: i64) {{
    xs[i].balance -= amount; xs[j].balance += amount; xs[i].ops += 1; xs[j].ops += 1;
}}
"""
write("accounts_index.cl", accounts_cl("", MOVE, "move_at(xs, i, j, (n % 5) as i64);", INDEX_HELPER))
# Per-object dynamic enforcement as a compiler would insert it (Swift-style
# access flag in each object). It needs the experimental mode to accept the
# call, then checks the flags itself.
FLAG_MOVE = """    assert(!a.busy); a.busy = true;
    assert(!b.busy); b.busy = true;
    a.balance -= amount; b.balance += amount; a.ops += 1; b.ops += 1;
    b.busy = false; a.busy = false;"""
write("accounts_flag.cl", accounts_cl(" pub busy: bool;", FLAG_MOVE, "move_funds(xs[i], xs[j], (n % 5) as i64);"))

ACCOUNTS_RS = f"""
use std::cell::RefCell;
const N: usize = {ACCOUNTS};
struct Account {{ balance: i64, ops: i64 }}
#[inline]
fn move_funds(a: &mut Account, b: &mut Account, amount: i64) {{
    a.balance -= amount; b.balance += amount; a.ops += 1; b.ops += 1;
}}
fn main() {{
    let mut xs: Vec<STORE> = (0..N).map(|k| NEW).collect();
    for n in 0..{ACCOUNT_CALLS}usize {{
        let i = (n * 7) % N;
        let j = (i + 1 + n % (N - 1)) % N;
        let amount = (n % 5) as i64;
        CALL
    }}
    let mut s = 0i64;
    for r in 0..N {{ let a = READ; s ^= a.balance + a.ops; }}
    let _ = &mut xs;
    std::process::exit((s % 251) as i32);
}}
"""
def accounts_rs(store, new, call, read):
    return ACCOUNTS_RS.replace("STORE", store).replace("NEW", new).replace("CALL", call).replace("READ", read)
write("accounts_split.rs", accounts_rs("Box<Account>", "Box::new(Account { balance: k as i64, ops: 0 })",
    "let [a, b] = xs.get_disjoint_mut([i, j]).unwrap(); move_funds(a, b, amount);", "&xs[r]"))
write("accounts_refcell.rs", accounts_rs("Box<RefCell<Account>>", "Box::new(RefCell::new(Account { balance: k as i64, ops: 0 }))",
    "move_funds(&mut xs[i].borrow_mut(), &mut xs[j].borrow_mut(), amount);", "xs[r].borrow()"))
write("accounts_index.rs", accounts_rs("Box<Account>", "Box::new(Account { balance: k as i64, ops: 0 })",
    "xs[i].balance -= amount; xs[j].balance += amount; xs[i].ops += 1; xs[j].ops += 1;", "&xs[r]"))

# Tasks: four spawned tasks, each with its own matrix. Async programs build
# through the Rust fallback, which runs synchronous phases on workers.
TASK_CALLS = 500_000
def tasks_cl(call):
    return MIX_CL + f"""
fn work(seed: i64): i64 {{
    let row: {{i64; {ROW}}} = {zero_row};
    var v: {{{{i64; {ROW}}}; {N_ROWS}}} = {matrix};
    var r: usize = 0;
    while r < {N_ROWS} {{ var c: usize = 0; while c < {ROW} {{ v[r][c] = (r * {ROW} + c) as i64 + seed; c += 1; }} r += 1; }}
    var n: usize = 0;
    while n < {TASK_CALLS} {{
        let i = (n * 7) % {N_ROWS};
        let j = (i + 1 + n % {N_ROWS - 1}) % {N_ROWS};
        {call}
        n += 1;
    }}
    var s: i64 = 0;
    r = 0;
    while r < {N_ROWS} {{ s = s ^ v[r][r]; r += 1; }}
    return s;
}}

fn job(seed: i64): async i64 {{ yield_now(); let s = work(seed); return s; }}

fn main(): async i32 {{
    let a = spawn(job(1)); let b = spawn(job(2)); let c = spawn(job(3)); let d = spawn(job(4));
    let s = a.join() ^ b.join() ^ c.join() ^ d.join();
    return (s % 251) as i32;
}}
"""
(here / "async").mkdir(exist_ok=True)
write("async/tasks_direct.cl", "use core.time.{yield_now};\n" + tasks_cl("mix(v[i], v[j]);"))
write("async/tasks_copy.cl", "use core.time.{yield_now};\n" + tasks_cl("var t = v[j]; mix(v[i], t); v[j] = t;"))
write("async/tasks_split.rs", f"""
const ROW: usize = {ROW};
const N: usize = {N_ROWS};
fn mix(a: &mut [i64; ROW], b: &mut [i64; ROW]) {{
    for k in 0..ROW {{ a[k] = a[k].wrapping_add(b[k]); b[k] ^= a[k] >> 3; }}
}}
fn work(seed: i64) -> i64 {{
    let mut v = [[0i64; ROW]; N];
    for r in 0..N {{ for c in 0..ROW {{ v[r][c] = (r * ROW + c) as i64 + seed; }} }}
    for n in 0..{TASK_CALLS}usize {{
        let i = (n * 7) % N;
        let j = (i + 1 + n % (N - 1)) % N;
        let [a, b] = v.get_disjoint_mut([i, j]).unwrap();
        mix(a, b);
    }}
    let mut s = 0i64;
    for r in 0..N {{ s ^= v[r][r]; }}
    s
}}
fn main() {{
    let handles: Vec<_> = (1..=4).map(|seed| std::thread::spawn(move || work(seed))).collect();
    let s = handles.into_iter().map(|h| h.join().unwrap()).fold(0, |a, b| a ^ b);
    std::process::exit((s % 251) as i32);
}}
""")
