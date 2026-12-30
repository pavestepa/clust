// Single-owner point storage for opaque, non-null values. A successful put
// transfers ownership. Replacement and removal return the previous owner.
// A get borrows the value until the next mutation. No operation clones it.
use crate.leaf_memory.release;
use crate.state.{zeroed, try_zeroed};

#[repr(C)]
struct Node {
    pub key: i32
    pub value: var *()
    pub next: var *Node
}

#[repr(C)]
struct Page {
    pub live: usize
    pub slots: var *var *()
}

#[repr(C)]
struct Table {
    pub pages: var *Page
    pub buckets: var *var *Node
    pub nodes: var *Node
    pub vacant: var *Node
    pub capacity: usize
    pub sparse: usize
    pub count: usize
    pub hash_only: u32
    pub destroy: extern "C" (var *()) => ()
}

const WIDTH: usize = 64;
const PROMOTE: usize = 8;
const BUDGET: usize = 131072;

fn page_count(): usize {
    return BUDGET / (size_of<Page>() + WIDTH * size_of<usize>());
}

unsafe fn page(t: var *Table, key: i32): var *Page {
    unsafe* {
        if key < 0 || (key as usize) / WIDTH >= page_count() || ((*t).pages as usize) == 0 {
            return (0 as usize) as var *Page;
        }
        return (*t).pages + (key as usize) / WIDTH;
    }
}

fn bucket(key: i32, capacity: usize): usize {
    // All products fit in 64 bits, including the two extreme signed keys.
    let bits = ((key as i64) + 2147483648) as usize;
    let mixed = bits * 2654435761;
    return (mixed ^ (mixed >> 32)) & (capacity - 1);
}

// Keep node storage at the same capacity as the bucket array. Only value
// pointers escape lookup. Growth may compact the nodes without moving any
// pointed-to value, and removal recycles a slot until the next growth.
unsafe fn grow(t: var *Table) {
    unsafe* {
        let old = (*t).buckets;
        let capacity = if (*t).capacity == 0 { 16 as usize } else { (*t).capacity * 2 };
        let bins = zeroed(capacity * size_of<usize>()) as var *var *Node;
        let nodes = zeroed(capacity * size_of<Node>()) as var *Node;
        var used: usize = 0;
        var i: usize = 0;
        while i < (*t).capacity {
            var n = *(old + i);
            while (n as usize) != 0 {
                let fresh = nodes + used;
                used += 1;
                let dst = bins + bucket((*n).key, capacity);
                (*fresh).key = (*n).key;
                (*fresh).value = (*n).value;
                (*fresh).next = *dst;
                *dst = fresh;
                n = (*n).next;
            }
            i += 1;
        }
        assert(used == (*t).sparse);
        release((*t).nodes as var *u8);
        release(old as var *u8);
        (*t).nodes = nodes;
        (*t).buckets = bins;
        (*t).vacant = (0 as usize) as var *Node;
        (*t).capacity = capacity;
    }
}

// Return the link itself so deletion also handles the head of a chain.
unsafe fn find(t: var *Table, key: i32): var *var *Node {
    unsafe* {
        var link = (*t).buckets + bucket(key, (*t).capacity);
        while (*link as usize) != 0 && (*(*link)).key != key {
            link = &var (*(*link)).next;
        }
        return link;
    }
}

unsafe fn unlink(t: var *Table, link: var *var *Node): var *() {
    unsafe* {
        let n = *link;
        let value = (*n).value;
        *link = (*n).next;
        (*n).value = (0 as usize) as var *();
        (*n).next = (*t).vacant;
        (*t).vacant = n;
        (*t).sparse = (*t).sparse - 1;
        return value;
    }
}

unsafe fn promote(t: var *Table, p: var *Page, base: usize) {
    unsafe* {
        let slots = try_zeroed(WIDTH * size_of<usize>()) as var *var *();
        if (slots as usize) == 0 { return; }
        var i: usize = 0;
        while i < WIDTH {
            let link = find(t, (base + i) as i32);
            if (*link as usize) != 0 { *(slots + i) = unlink(t, link); }
            i += 1;
        }
        (*p).slots = slots;
    }
}

pub extern "C" fn clust_table_new(destroy: extern "C" (var *()) => ()): var *Table {
    unsafe* {
        let t = zeroed(size_of<Table>()) as var *Table;
        grow(t);
        (*t).destroy = destroy;
        return t;
    }
}

pub extern "C" fn clust_table_put(t: var *Table, key: i32, value: var *()): var *() {
    unsafe* {
        assert((value as usize) != 0);
        if (*t).hash_only == 0 && key >= 0 && (key as usize) / WIDTH < page_count() && ((*t).pages as usize) == 0 {
            (*t).pages = try_zeroed(page_count() * size_of<Page>()) as var *Page;
            // Do not start counting midway through an existing sparse page.
            if ((*t).pages as usize) == 0 { (*t).hash_only = 1; }
        }
        let p = page(t, key);
        if (p as usize) != 0 && ((*p).slots as usize) != 0 {
            let slot = (*p).slots + ((key as usize) % WIDTH);
            let old = *slot;
            *slot = value;
            if (old as usize) != 0 { return old; }
        } else {
            var link = find(t, key);
            let current = *link;
            if (current as usize) != 0 {
                let old = (*current).value;
                (*current).value = value;
                return old;
            }
            if (*t).sparse == (*t).capacity {
                grow(t);
                link = find(t, key);
            }
            var n = (*t).vacant;
            if (n as usize) != 0 { (*t).vacant = (*n).next; }
            else { n = (*t).nodes + (*t).sparse; }
            (*n).next = (0 as usize) as var *Node;
            (*n).value = value;
            (*n).key = key;
            *link = n;
            (*t).sparse = (*t).sparse + 1;
        }
        if (p as usize) != 0 {
            (*p).live = (*p).live + 1;
            if (*p).live >= PROMOTE && ((*p).slots as usize) == 0 {
                promote(t, p, (key as usize) / WIDTH * WIDTH);
            }
        }
        (*t).count = (*t).count + 1;
        return (0 as usize) as var *();
    }
}

pub extern "C" fn clust_table_get(t: var *Table, key: i32): var *() {
    unsafe* {
        let p = page(t, key);
        if (p as usize) != 0 && ((*p).slots as usize) != 0 {
            return *((*p).slots + ((key as usize) % WIDTH));
        }
        let n = *find(t, key);
        if (n as usize) == 0 { return (0 as usize) as var *(); }
        return (*n).value;
    }
}

pub extern "C" fn clust_table_remove(t: var *Table, key: i32): var *() {
    unsafe* {
        let p = page(t, key);
        var old = (0 as usize) as var *();
        if (p as usize) != 0 && ((*p).slots as usize) != 0 {
            let slot = (*p).slots + ((key as usize) % WIDTH);
            old = *slot;
            *slot = (0 as usize) as var *();
        } else {
            let link = find(t, key);
            if (*link as usize) != 0 { old = unlink(t, link); }
        }
        if (old as usize) != 0 {
            (*t).count = (*t).count - 1;
            if (p as usize) != 0 { (*p).live = (*p).live - 1; }
        }
        return old;
    }
}

pub extern "C" fn clust_table_len(t: var *Table): usize {
    unsafe* { return (*t).count; }
}

pub extern "C" fn clust_table_drop(t: var *Table) {
    unsafe* {
        let destroy = (*t).destroy;
        var i: usize = 0;
        while i < (*t).capacity {
            let link = (*t).buckets + i;
            while (*link as usize) != 0 {
                let old = unlink(t, link);
                if destroy != null { destroy(old); }
            }
            i += 1;
        }
        release((*t).nodes as var *u8);
        release((*t).buckets as var *u8);
        i = 0;
        while ((*t).pages as usize) != 0 && i < page_count() {
            let slots = (*((*t).pages + i)).slots;
            if (slots as usize) != 0 {
                var j: usize = 0;
                while destroy != null && j < WIDTH {
                    let old = *(slots + j);
                    if (old as usize) != 0 { destroy(old); }
                    j += 1;
                }
                release(slots as var *u8);
            }
            i += 1;
        }
        release((*t).pages as var *u8);
        release(t as var *u8);
    }
}

#[repr(C)]
struct BufferFrame {
    pub input: *u8
    pub length: usize
    pub first: var *u8
    pub first_capacity: usize
    pub second: var *u8
    pub second_capacity: usize
    pub a: usize
    pub b: usize
}

// A synchronous callback has exclusive access to both nonoverlapping scratch
// spans. Reject invalid lengths before publishing either count.
pub extern "C" fn clust_buffer_run(frame: var *BufferFrame, invoke: extern "C" (var *BufferFrame) => ()): u32 {
    unsafe* {
        let a = (*frame).first_capacity;
        let b = (*frame).second_capacity;
        (*frame).a = 0;
        (*frame).b = 0;
        if invoke == null { return 0; }
        invoke(frame);
        if (*frame).a > a || (*frame).b > b {
            (*frame).a = 0;
            (*frame).b = 0;
            return 0;
        }
        return 1;
    }
}
