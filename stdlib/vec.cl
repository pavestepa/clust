use core.storage.{OwnedBuffer, BufferResult};
use core.option.{Option};

// One owner for all elements. Growth transfers values without cloning them.
pub class Vec<T> {
    buffer: OwnedBuffer<T>

    new() {
        self.buffer = OwnedBuffer<T>.make(0);
    }

    // The native vector layout releases its allocation at this lifecycle hook.
    drop() {}

    pub len(self): usize {
        return self.buffer.len();
    }

    pub capacity(self): usize {
        return self.buffer.capacity();
    }

    pub reserve(var self, capacity: usize) {
        self.buffer.reserve(capacity);
    }

    pub push(var self, value: T) {
        if self.buffer.len() == self.buffer.capacity() {
            let current = self.buffer.capacity();
            let capacity: usize = if current == 0 { 4 } else { current * 2 };
            self.reserve(capacity);
        }
        match self.buffer.push(value) {
            BufferResult.None => {},
            BufferResult.Some(rejected) => { assert(false); },
        };
    }

    pub pop(var self): Option<T> {
        return match self.buffer.pop() {
            BufferResult.Some(value) => Option.Some(value),
            BufferResult.None => Option.None,
        };
    }

    pub at(self, index: usize): T {
        return self.buffer.at(index);
    }

    pub __index_write(var self, index: usize): T {
        return self.buffer.write_slot(index);
    }

    pub set(var self, index: usize, value: T) {
        self.buffer.set(index, value);
    }

    pub is_empty(self): bool { return self.len() == 0; }

    pub insert(var self, index: usize, value: T) {
        assert(index <= self.len());
        var i = self.len();
        self.push(value);
        while i > index {
            self.swap(i - 1, i);
            i -= 1;
        }
    }

    pub remove(var self, index: usize): Option<T> {
        if index >= self.len() { return Option.None; }
        var i = index;
        while i + 1 < self.len() {
            self.swap(i, i + 1);
            i += 1;
        }
        return self.pop();
    }

    pub swap(var self, left: usize, right: usize) {
        self.buffer.swap(left, right);
    }

    pub reverse(var self) {
        var i: usize = 0;
        let n = self.len();
        while i < n / 2 {
            self.swap(i, n - 1 - i);
            i += 1;
        }
    }

    pub extend(var self, other: Vec<T>) {
        let capacity = self.len() + other.len();
        self.reserve(capacity);
        var i: usize = 0;
        while i < other.len() {
            self.push(other.at(i).__clone_element());
            i += 1;
        }
    }

    pub contains(self, value: T, equal: (T, T) => bool): bool {
        var i: usize = 0;
        while i < self.len() {
            let item = self.at(i).__copy_element();
            let target = value.__copy_element();
            if equal(item, target) { return true; }
            i += 1;
        }
        return false;
    }

    // Stable single pass. Every slot stays initialized during callbacks.
    pub retain(var self, keep: (T) => bool) {
        var read: usize = 0;
        var write: usize = 0;
        while read < self.len() {
            let item = self.at(read).__copy_element();
            if keep(item) {
                if read != write { self.swap(read, write); }
                write += 1;
            }
            read += 1;
        }
        while write < self.len() { self.drop_last(); }
    }

    pub fn clone(self): Vec<T> {
        var result = Vec<T>.new();
        result.reserve(self.len());
        var index: usize = 0;
        while index < self.len() {
            result.push(self.at(index).__clone_element());
            index += 1;
        }
        return result;
    }

    pub fn copy(self): Vec<T> {
        var result = Vec<T>.new();
        result.reserve(self.len());
        var index: usize = 0;
        while index < self.len() {
            result.push(self.at(index).__copy_element());
            index += 1;
        }
        return result;
    }

    // Remove the final slot before invoking any user destructor. The
    // native implementation runs the destructor directly in that slot.
    pub drop_last(var self): bool {
        if self.len() == 0 { return false; }
        self.pop();
        return true;
    }

    pub clear(var self) {
        self.buffer.clear();
    }
}
