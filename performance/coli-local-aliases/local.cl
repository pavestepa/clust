class State {
    pub x: u64
    new(seed: u64) { self.x = seed; }
}

pub extern "C" fn kernel(seed: u64, rounds: u64): u64 {
    var state = State.new(seed);
    let read = state;
    var n = rounds;
    while n > 0 {
        state.x = read.x ^ (read.x << 13);
        state.x = read.x ^ (read.x >> 7);
        state.x = read.x ^ (read.x << 17);
        n -= 1;
    }
    return read.x;
}
