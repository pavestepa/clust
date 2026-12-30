use crate.state.{Owner, Fiber, cancelled, now, enqueue};

extern "C" fn realloc(data: var *u8, bytes: usize): var *u8;

unsafe fn earlier(a: var *Fiber, b: var *Fiber): bool {
    unsafe* {
        if (*a).timer_cancelled != (*b).timer_cancelled {
            return (*a).timer_cancelled > (*b).timer_cancelled;
        }
        return (*a).deadline < (*b).deadline ||
            ((*a).deadline == (*b).deadline && (*a).sequence < (*b).sequence);
    }
}

pub unsafe fn park(s: var *Owner, f: var *Fiber, ms: u64) {
    unsafe* {
        let start = now();
        let limit: u64 = 18446744073709551615;
        if ms > (limit - start) / 1000000 {
            *(*f).fault = true;
            enqueue(s, f);
            return;
        }
        if cancelled(f) { enqueue(s, f); return; }
        (*f).deadline = start + ms * 1000000;
        (*f).sequence = (*s).sequence;
        (*s).sequence = (*s).sequence + 1;
        var i = (*s).count;
        if i == (*s).capacity {
            let capacity = if i == 0 { 16 as usize } else { i * 2 };
            let data = realloc((*s).heap as var *u8, capacity * size_of<usize>());
            assert((data as usize) != 0);
            (*s).heap = data as var *var *Fiber;
            (*s).capacity = capacity;
        }
        let heap = (*s).heap;
        while i != 0 {
            let parent = (i - 1) / 2;
            let other = *(heap + parent);
            if !earlier(f, other) { break; }
            *(heap + i) = other;
            i = parent;
        }
        *(heap + i) = f;
        (*s).count = (*s).count + 1;
    }
}

unsafe fn sift(heap: var *var *Fiber, start: usize, n: usize) {
    unsafe* {
        var i = start;
        let f = *(heap + i);
        while i < n / 2 {
            var j = i * 2 + 1;
            if j + 1 < n && earlier(*(heap + j + 1), *(heap + j)) { j += 1; }
            let child = *(heap + j);
            if !earlier(child, f) { break; }
            *(heap + i) = child;
            i = j;
        }
        *(heap + i) = f;
    }
}

// Cancellation visits sleeping tasks only on a change in the task tree.
// Put cancelled timers in the ready queue before expiring ordinary timers.
pub unsafe fn wake(s: var *Owner) {
    unsafe* {
        let heap = (*s).heap;
        var n = (*s).count;
        if (*s).changed != 0 {
            var i: usize = 0;
            var changed = false;
            while i < n {
                let f = *(heap + i);
                if cancelled(f) { (*f).timer_cancelled = 1; changed = true; }
                i += 1;
            }
            // Preserve deadline and insertion order within the cancelled set.
            if changed {
                i = n / 2;
                while i != 0 { i -= 1; sift(heap, i, n); }
            }
        }
        let current = now();
        var budget: usize = 64;
        while n != 0 {
            let f = *heap;
            if (*f).timer_cancelled != 0 { (*f).timer_cancelled = 0; }
            else {
                if budget == 0 || (*f).deadline > current { break; }
                budget -= 1;
            }
            enqueue(s, f);
            n -= 1;
            if n != 0 { *heap = *(heap + n); sift(heap, 0, n); }
        }
        (*s).count = n;
    }
}

pub unsafe fn remaining(s: var *Owner): u64 {
    unsafe* {
        if (*s).count == 0 { return 18446744073709551615; }
        let deadline = (*(*(*s).heap)).deadline;
        let current = now();
        if current >= deadline { return 0; }
        return deadline - current;
    }
}
