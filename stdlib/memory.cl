use core.option.Option;

// POSIX storage for native runtime code. All lengths are in bytes unless
// an explicit element size is supplied.
extern "C" fn posix_memalign(slot: var *var *u8, alignment: usize, bytes: usize): i32;
extern "C" fn free(data: var *u8);
extern "C" fn memcpy(dst: var *u8, src: *u8, bytes: usize): var *u8;
extern "C" fn memmove(dst: var *u8, src: *u8, bytes: usize): var *u8;
extern "C" fn memset(dst: var *u8, value: i32, bytes: usize): var *u8;

// Null represents both an empty allocation and failure. Successful storage
// is uninitialized and must be released exactly once.
pub fn allocate(count: usize, stride: usize, alignment: usize): var *u8 {
    unsafe* {
        var data = (0 as usize) as var *u8;
        if count == 0 || stride == 0 || alignment == 0 { return data; }
        let limit: usize = 9223372036854775807;
        if (alignment & (alignment - 1)) != 0 || alignment > limit || count > limit / stride { return data; }
        let minimum = size_of<usize>();
        let actual = if alignment < minimum { minimum } else { alignment };
        if posix_memalign(&var data, actual, count * stride) != 0 {
            return (0 as usize) as var *u8;
        }
        return data;
    }
}

// The argument must be null or the original live allocation base.
pub unsafe fn release(data: var *u8) {
    unsafe* { free(data); }
}

// The source must be readable and the destination writable for the supplied
// length. Only move_bytes permits overlap. Neither operation runs drop.
pub unsafe fn copy_bytes(dst: var *u8, src: *u8, bytes: usize) {
    if bytes != 0 { unsafe* { memcpy(dst, src, bytes); } }
}

pub unsafe fn move_bytes(dst: var *u8, src: *u8, bytes: usize) {
    if bytes != 0 { unsafe* { memmove(dst, src, bytes); } }
}

// The destination must be writable. The caller must establish that the
// resulting bit pattern is valid before performing a typed read.
pub unsafe fn zero_bytes(dst: var *u8, bytes: usize) {
    if bytes != 0 { unsafe* { memset(dst, 0, bytes); } }
}

// Fixed-capacity storage for plain values. Only the initialized prefix
// [0, len) is readable. Pop transfers a value out of the prefix. Closing
// discards the remaining plain values and releases the allocation once.
pub class PlainBuffer<T: Plain> {
    base: var *T
    used: usize
    limit: usize

    new(capacity: usize) {
        self.used = 0;
        unsafe* {
            let bytes = allocate(capacity, size_of<T>(), align_of<T>());
            self.base = bytes as var *T;
            self.limit = if (bytes as usize) == 0 { 0 } else { capacity };
        }
    }

    pub len(self): usize { return self.used; }
    pub capacity(self): usize { return self.limit; }

    pub push(var self, value: T): bool {
        if self.used == self.limit { return false; }
        unsafe* { *(self.base + self.used) = value; }
        self.used += 1;
        return true;
    }

    pub pop(var self): Option<T> {
        if self.used == 0 { return Option.None; }
        self.used -= 1;
        unsafe* { return Option.Some(*(self.base + self.used)); }
    }

    pub close(var self) {
        if self.limit == 0 { return; }
        self.limit = 0;
        self.used = 0;
        unsafe* {
            release(self.base as var *u8);
            self.base = (0 as usize) as var *T;
        }
    }

    drop() { self.close(); }
}

// The native vector owns the allocation and tracks its initialized prefix.
// Reserve exactly once. No successful operation can relocate a live slot.
pub class OwnedSlots<T> {
    entries: Array<T>
    bound: usize

    new(capacity: usize) {
        var entries: Array<T> = [];
        entries.reserve(capacity);
        self.entries = entries;
        self.bound = capacity;
    }

    pub len(self): usize { return self.entries.len(); }
    pub capacity(self): usize { return self.bound; }

    // Return the original owner if no slot is free.
    pub initialize(var self, value: T): Option<T> {
        if self.entries.len() == self.bound { return Option.Some(value); }
        self.entries.push(value);
        return Option.None;
    }

    // Vacate the slot before exposing the removed owner.
    pub take(var self): Option<T> { return self.entries.pop(); }

    // Check both bounds before moving. A rejected transfer leaves both
    // buffers unchanged and never constructs a second owner.
    pub move_last_from(var self, var source: OwnedSlots<T>): bool {
        if self.entries.len() == self.bound { return false; }
        return match source.take() {
            Option.Some(value) => { self.entries.push(value); true },
            Option.None => false,
        };
    }

    pub drop_last(var self): bool { return self.entries.drop_last(); }

    // Clear the initialized prefix before running user destructors.
    pub drop_all(var self) { self.entries.clear(); }
}
