class State {
    pub x: u64
    new(seed: u64) { self.x = seed; }
    pub fn read(self): u64 { return self.x; }
}

fn relay(s: State): State { return s; }
fn forward(s: State): State { return relay(s); }
fn step(var s: State, key: u64) {
    s.x = ((s.x >> 11) | (s.x << 53)) ^ key;
}

pub extern "C" fn kernel(seed: u64, rounds: u64): u64 {
    var state = State.new(seed);
    let observer = forward(state);
    var n = rounds;
    while n > 0 {
        step(state, n);
        let key = observer.read() >> 19;
        step(state, key);
        n -= 1;
    }
    return observer.read();
}
