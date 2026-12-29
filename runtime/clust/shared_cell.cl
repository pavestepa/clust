use crate.shared_word.{load_word, commit_word};
use crate.leaf_memory.{reserve, release, copy};

extern "C" fn clust_leaf_mutex_size(): usize;
extern "C" fn clust_leaf_mutex_init(mutex: var *());
extern "C" fn clust_leaf_mutex_lock(mutex: var *());
extern "C" fn clust_leaf_mutex_unlock(mutex: var *());
extern "C" fn clust_leaf_mutex_destroy(mutex: var *());

// A single allocation holds the strong count, immutable lane count, n
// aligned u64 lanes and, for records only, a stable platform mutex.
pub extern "C" fn clust_shared_new_v1(words: *u64, n: usize): var *u64 {
    unsafe* {
        let width = size_of<u64>();
        let limit: usize = 9223372036854775807;
        let extra = if n == 1 { 0 as usize } else { clust_leaf_mutex_size() };
        // The generated caller has no null or allocation failure branch.
        assert(n <= (limit - extra) / width - 2);
        let cell = reserve((n + 2) * width + extra) as var *u64;
        assert((cell as usize) != 0);
        *cell = 1;
        *(cell + 1) = n as u64;
        let data = cell + 2;
        copy(data as var *u8, words as *u8, n * width);
        if n != 1 { clust_leaf_mutex_init((data + n) as var *()); }
        return cell;
    }
}

pub extern "C" fn clust_shared_retain_v1(cell: var *u64) {
    unsafe* {
        let old = atomic_fetch_add(cell, 1, "relaxed");
        assert(old > 0 && old < 9223372036854775807);
    }
}

// Drop consumes one owning slot. Only the last owner destroys the mutex.
pub extern "C" fn clust_shared_drop_v1(slot: *var *u64) {
    unsafe* {
        let cell = *slot;
        let old = atomic_fetch_sub(cell, 1, "acq_rel");
        assert(old != 0);
        if old == 1 {
            let n = *(cell + 1) as usize;
            if n != 1 { clust_leaf_mutex_destroy((cell + 2 + n) as var *()); }
            release(cell as var *u8);
        }
    }
}

pub extern "C" fn clust_shared_load_v1(cell: var *u64, out: var *u64, n: usize) {
    unsafe* {
        assert(*(cell + 1) == (n as u64));
        let data = cell + 2;
        if n == 1 { *out = load_word(data as *u64); return; }
        let lock = (data + n) as var *();
        clust_leaf_mutex_lock(lock);
        copy(out as var *u8, data as *u8, n * size_of<u64>());
        clust_leaf_mutex_unlock(lock);
    }
}

// The candidate contains the expected snapshot followed by its replacement.
// The C boundary narrows this 0/1 result to the byte required by runtime v1.
pub extern "C" fn clust_leaf_commit(cell: var *u64, words: *u64, n: usize): u32 {
    unsafe* {
        assert(*(cell + 1) == (n as u64));
        let data = cell + 2;
        if n == 1 {
            if commit_word(data, *words, *(words + 1)) { return 1; }
            return 0;
        }
        let lock = (data + n) as var *();
        clust_leaf_mutex_lock(lock);
        var i: usize = 0;
        while i < n && *(data + i) == *(words + i) { i += 1; }
        if i == n { copy(data as var *u8, (words + n) as *u8, n * size_of<u64>()); }
        clust_leaf_mutex_unlock(lock);
        if i == n { return 1; }
        return 0;
    }
}
