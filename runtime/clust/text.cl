use crate.leaf_memory.{reserve, release, copy};

// A single process-wide list retains joined bytes through executable drain.
// The platform supplies storage for its head. All accesses are atomic.
extern "C" fn clust_leaf_text_head(): var *usize;

pub extern "C" fn clust_text_join_v1(a: *u8, n: usize, b: *u8, m: usize): *u8 {
    unsafe* {
        let header = size_of<usize>();
        let limit: usize = 9223372036854775807;
        if n > limit - header || m > limit - header - n { return (0 as usize) as *u8; }
        let length = n + m;
        // An empty string also has a live non-null address.
        let bytes = if length == 0 { 1 as usize } else { length };
        let node = reserve(header + bytes);
        if (node as usize) == 0 { return (0 as usize) as *u8; }
        let data = node + header;
        copy(data, a, n);
        copy(data + n, b, m);

        // Only the owner writes the link before publication. No nodes are
        // removed while joins are allowed, so a failed CAS can simply retry.
        let head = clust_leaf_text_head();
        var prior = atomic_load(head, "relaxed");
        loop {
            *(node as var *usize) = prior;
            let seen = atomic_compare_exchange(head, prior, node as usize, "release", "relaxed");
            if seen == prior { return data as *u8; }
            prior = seen;
        }
    }
}

// The executable calls finish only after all readers and writers have joined.
pub extern "C" fn clust_text_finish_v1() {
    unsafe* {
        var next = atomic_exchange(clust_leaf_text_head(), 0, "acquire");
        while next != 0 {
            let node = next as var *u8;
            next = *(node as *usize);
            release(node);
        }
    }
}
