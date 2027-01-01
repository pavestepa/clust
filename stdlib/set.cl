use core.map.Map;
use core.option.{is_none, is_some};

// Set algebra uses the left operand's key policy. Both operands must
// agree on equality. Results own independent insertion-ordered storage.
pub class Set<T: Copy> {
    members: Map<T, bool>
    hash_key: (T) => usize
    equal_keys: (T, T) => bool

    new(hash_key: (T) => usize, equal_keys: (T, T) => bool) {
        self.members = Map<T, bool>.new(hash_key, equal_keys);
        self.hash_key = hash_key;
        self.equal_keys = equal_keys;
    }

    pub len(self): usize { return self.members.len(); }
    pub is_empty(self): bool { return self.members.is_empty(); }
    pub contains(self, key: T): bool { return self.members.contains(key); }
    pub insert(var self, key: T): bool { return is_none(self.members.insert(key, true)); }
    pub remove(var self, key: T): bool { return is_some(self.members.remove(key)); }
    pub values(self): Array<T> { return self.members.keys(); }

    pub union(self, other: Set<T>): Set<T> {
        var result = Set<T>.new(self.hash_key, self.equal_keys);
        let left = self.values();
        let right = other.values();
        var i: usize = 0;
        while i < left.len() {
            result.insert(left.at(i));
            i += 1;
        }
        i = 0;
        while i < right.len() {
            result.insert(right.at(i));
            i += 1;
        }
        return result;
    }

    pub intersection(self, other: Set<T>): Set<T> {
        var result = Set<T>.new(self.hash_key, self.equal_keys);
        let left = self.values();
        var i: usize = 0;
        while i < left.len() {
            let item = left.at(i);
            if other.contains(item) { result.insert(item); }
            i += 1;
        }
        return result;
    }
}
