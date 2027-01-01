use core.option.Option;

// Dense entries preserve insertion order. The open-addressed index stores
// one-based entry numbers, with zero denoting a free bucket.
pub class Map<K: Copy, V: Copy> {
    hashes: Array<usize>
    entries: Array<K>
    data: Array<V>
    buckets: Array<usize>
    hash_key: (K) => usize
    equal_keys: (K, K) => bool

    new(hash_key: (K) => usize, equal_keys: (K, K) => bool) {
        let hashes: Array<usize> = [];
        let entries: Array<K> = [];
        let data: Array<V> = [];
        let buckets: Array<usize> = [];
        self.hashes = hashes;
        self.entries = entries;
        self.data = data;
        self.buckets = buckets;
        self.hash_key = hash_key;
        self.equal_keys = equal_keys;
    }

    pub len(self): usize { return self.entries.len(); }
    pub is_empty(self): bool { return self.len() == 0; }

    locate(self, key: K, hash: usize): usize {
        let equal = self.equal_keys;
        let size = self.buckets.len();
        var slot = hash % size;
        while self.buckets.at(slot) != 0 {
            let i = self.buckets.at(slot) - 1;
            if self.hashes.at(i) == hash {
                let current = self.entries.at(i);
                if equal(current, key) { return slot; }
            }
            slot = (slot + 1) % size;
        }
        return slot;
    }

    rebuild(var self, size: usize) {
        self.buckets.reserve(size);
        self.buckets.clear();
        while self.buckets.len() < size { self.buckets.push(0); }
        var i: usize = 0;
        while i < self.len() {
            var slot = self.hashes.at(i) % size;
            while self.buckets.at(slot) != 0 { slot = (slot + 1) % size; }
            self.buckets.set(slot, i + 1);
            i += 1;
        }
    }

    pub insert(var self, key: K, value: V): Option<V> {
        let compute = self.hash_key;
        let hash = compute(key);
        let size = self.buckets.len();
        if size == 0 { self.rebuild(8); }
        else if self.len() >= size - size / 4 { self.rebuild(size * 2); }
        let slot = self.locate(key, hash);
        let entry = self.buckets.at(slot) + 0;
        if entry != 0 {
            let previous = self.data.at(entry - 1);
            self.data.set(entry - 1, value);
            return Option.Some(previous);
        }
        self.hashes.push(hash);
        self.entries.push(key);
        self.data.push(value);
        let count = self.len();
        self.buckets.set(slot, count);
        return Option.None;
    }

    pub get(self, key: K): Option<V> {
        if self.is_empty() { return Option.None; }
        let compute = self.hash_key;
        let entry = self.buckets.at(self.locate(key, compute(key)));
        if entry == 0 { return Option.None; }
        return Option.Some(self.data.at(entry - 1));
    }

    pub contains(self, key: K): bool {
        return match self.get(key) {
            Option.Some(_) => true,
            Option.None => false,
        };
    }

    pub remove(var self, key: K): Option<V> {
        if self.is_empty() { return Option.None; }
        let compute = self.hash_key;
        let entry = self.buckets.at(self.locate(key, compute(key))) + 0;
        if entry == 0 { return Option.None; }
        let i = entry - 1;
        self.entries.remove(i);
        self.hashes.remove(i);
        let value = self.data.remove(i);
        let size = self.buckets.len();
        self.rebuild(size);
        return value;
    }

    pub keys(self): Array<K> { return self.entries.copy(); }
    pub values(self): Array<V> { return self.data.copy(); }
}
