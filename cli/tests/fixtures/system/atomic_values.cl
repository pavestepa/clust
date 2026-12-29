fn main(): i32 {
    var word: u64 = 0;
    var signed: i32 = -1;
    unsafe* {
        let p = &var word;
        atomic_store(p, 40, "release");
        assert(atomic_load(&word, "acquire") == 40);
        assert(atomic_exchange(p, 41, "acq_rel") == 40);
        assert(atomic_compare_exchange(p, 40, 100, "acq_rel", "acquire") == 41);
        assert(atomic_compare_exchange(p, 41, 42, "seq_cst", "seq_cst") == 41);
        assert(atomic_fetch_add(p, 8, "relaxed") == 42);
        assert(atomic_fetch_sub(p, 8, "release") == 50);
        assert(atomic_fetch_and(p, 15, "acquire") == 42);
        assert(atomic_fetch_or(p, 32, "seq_cst") == 10);
        assert(atomic_fetch_xor(p, 3, "acq_rel") == 42);
        atomic_fence("acquire");
        atomic_fence("release");
        atomic_fence("acq_rel");
        atomic_fence("seq_cst");
        assert(atomic_load(p, "relaxed") == 41);
        assert(atomic_fetch_add(&var signed, 2, "relaxed") == -1);
        assert(atomic_load(&signed, "seq_cst") == 1);
        return (atomic_load(p, "acquire") as i32) + signed;
    }
}
