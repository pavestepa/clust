class Pair {
    pub x: u64
    pub y: u64
    new(seed: u64) { self.x = seed; self.y = seed ^ 101; }
    pub fn left(var self) { self.x = self.x ^ (self.y << 11); }
    pub fn right(var self) { self.y = self.y ^ (self.x >> 3); }
}

pub extern "C" fn kernel(seed: u64, rounds: u64): u64 {
    var pair = Pair.new(seed);
    var other = pair;
    var n = rounds;
    while n > 0 {
        pair.left();
        other.right();
        pair.y = other.y ^ n;
        n -= 1;
    }
    return other.x ^ pair.y;
}
