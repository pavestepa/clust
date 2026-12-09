class Account { pub balance: i64; pub ops: i64; new(b: i64) { self.balance = b; self.ops = 0; } }

fn move_funds(var a: Account, var b: Account, amount: i64) {
    a.balance -= amount; b.balance += amount; a.ops += 1; b.ops += 1;
}

fn move_at(var xs: {Account; 64}, i: usize, j: usize, amount: i64) {
    xs[i].balance -= amount; xs[j].balance += amount; xs[i].ops += 1; xs[j].ops += 1;
}

fn main(): i32 {
    var xs = {Account.new(0), Account.new(1), Account.new(2), Account.new(3), Account.new(4), Account.new(5), Account.new(6), Account.new(7), Account.new(8), Account.new(9), Account.new(10), Account.new(11), Account.new(12), Account.new(13), Account.new(14), Account.new(15), Account.new(16), Account.new(17), Account.new(18), Account.new(19), Account.new(20), Account.new(21), Account.new(22), Account.new(23), Account.new(24), Account.new(25), Account.new(26), Account.new(27), Account.new(28), Account.new(29), Account.new(30), Account.new(31), Account.new(32), Account.new(33), Account.new(34), Account.new(35), Account.new(36), Account.new(37), Account.new(38), Account.new(39), Account.new(40), Account.new(41), Account.new(42), Account.new(43), Account.new(44), Account.new(45), Account.new(46), Account.new(47), Account.new(48), Account.new(49), Account.new(50), Account.new(51), Account.new(52), Account.new(53), Account.new(54), Account.new(55), Account.new(56), Account.new(57), Account.new(58), Account.new(59), Account.new(60), Account.new(61), Account.new(62), Account.new(63)};
    var n: usize = 0;
    while n < 50000000 {
        let i = (n * 7) % 64;
        let j = (i + 1 + n % 63) % 64;
        move_at(xs, i, j, (n % 5) as i64);
        n += 1;
    }
    var s: i64 = 0;
    var r: usize = 0;
    while r < 64 { s = s ^ (xs[r].balance + xs[r].ops); r += 1; }
    return (s % 251) as i32;
}
