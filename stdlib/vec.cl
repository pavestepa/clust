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
