pub extern "C" fn add_many(address: var *u64, count: u32) {
    var i: u32 = 0;
    unsafe* {
        while i < count {
            atomic_fetch_add(address, 1, "relaxed");
            i += 1;
        }
    }
}

pub extern "C" fn retry_many(address: var *u64, count: u32) {
    var i: u32 = 0;
    unsafe* {
        while i < count {
            let old = atomic_load(address, "acquire");
            if atomic_compare_exchange(address, old, old + 1, "acq_rel", "acquire") == old { i += 1; }
        }
    }
}

// One writer and one reader own the payload in alternating phases.
// A zero flag returns the slot to the writer after each read.
pub extern "C" fn publish_many(flag: var *u32, data: var *u64, count: u64) {
    var n: u64 = 0;
    unsafe* {
        while n < count {
            while atomic_load(flag, "acquire") != 0 {}
            n += 1;
            *data = n;
            atomic_store(flag, 1, "release");
        }
    }
}

pub extern "C" fn receive_many(flag: var *u32, data: *u64, count: u64): i32 {
    var n: u64 = 0;
    unsafe* {
        while n < count {
            while atomic_load(flag, "acquire") != 1 {}
            n += 1;
            if *data != n { return 1; }
            atomic_store(flag, 0, "release");
        }
    }
    return 0;
}
