use core.time.{yield_now};
fn spin(input: u64): u64 { var n = input; var s: u64 = 0; while n > 1 { var k = n; while k != 1 { if k % 2 == 0 { k = k / 2; } else { k = 3 * k + 1; } s += 1; } n -= 1; } return s; }
fn job(): async u64 { yield_now(); let r = spin(1500000); return r; }
fn main(): async i32 { let a = spawn(job()); let b = spawn(job()); let c = spawn(job()); let d = spawn(job()); return ((a.join() + b.join() + c.join() + d.join()) % 251) as i32; }
