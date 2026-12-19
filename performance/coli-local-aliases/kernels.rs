// The C harness supplies both arguments at runtime. Each build exports one kernel.
#[cfg(local)]
#[no_mangle]
pub extern "C" fn kernel(mut seed: u64, mut n: u64) -> u64 {
    while n != 0 {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        n -= 1;
    }
    seed
}

#[cfg(alternate)]
#[no_mangle]
pub extern "C" fn kernel(mut x: u64, mut n: u64) -> u64 {
    let mut y = x ^ 101;
    while n != 0 {
        x ^= y << 11;
        y = (y ^ n) ^ (x >> 3);
        n -= 1;
    }
    x ^ y
}

#[cfg(forward)]
#[no_mangle]
pub extern "C" fn kernel(mut state: u64, mut n: u64) -> u64 {
    #[inline(always)]
    fn step(state: &mut u64, key: u64) {
        *state = state.rotate_right(11) ^ key;
    }
    while n != 0 {
        step(&mut state, n);
        let key = state >> 19;
        step(&mut state, key);
        n -= 1;
    }
    state
}
