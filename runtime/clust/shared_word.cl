// The caller owns an initialized, naturally aligned lane for the entire
// operation. Concurrent accesses to the same lane must all be atomic.
pub unsafe fn load_word(address: *u64): u64 {
    unsafe* { return atomic_load(address, "acquire"); }
}

// Match the single-word transaction contract of the Rust shared provider.
// A failed comparison observes a fresh snapshot without changing the lane.
pub unsafe fn commit_word(address: var *u64, before: u64, after: u64): bool {
    unsafe* {
        return atomic_compare_exchange(address, before, after, "acq_rel", "acquire") == before;
    }
}
