use std::cell::RefCell;
const N: usize = 64;
struct Account { balance: i64, ops: i64 }
#[inline]
fn move_funds(a: &mut Account, b: &mut Account, amount: i64) {
    a.balance -= amount; b.balance += amount; a.ops += 1; b.ops += 1;
}
fn main() {
    let mut xs: Vec<Box<Account>> = (0..N).map(|k| Box::new(Account { balance: k as i64, ops: 0 })).collect();
    for n in 0..50000000usize {
        let i = (n * 7) % N;
        let j = (i + 1 + n % (N - 1)) % N;
        let amount = (n % 5) as i64;
        xs[i].balance -= amount; xs[j].balance += amount; xs[i].ops += 1; xs[j].ops += 1;
    }
    let mut s = 0i64;
    for r in 0..N { let a = &xs[r]; s ^= a.balance + a.ops; }
    let _ = &mut xs;
    std::process::exit((s % 251) as i32);
}
