use core.map.Map;
use core.set.Set;
use core.cmp.{Eq, Ord, equal_i32, equal_str, compare_i32, compare_str};
use core.hash.{Hash, hash_i32, hash_str};
use core.option.{is_none, unwrap_or};
use core.sort.{sort, sort_by, binary_search, binary_search_by};

[Copy] class Key: Eq<Key>, Ord<Key>, Hash {
    pub n: i32
    new(n: i32) { self.n = n; }
    pub fn equals(self, other: Key): bool { return self.n == other.n; }
    pub fn compare(self, other: Key): i32 { return compare_i32(self.n, other.n); }
    pub fn hash(self): usize { return hash_i32(self.n); }
}

fn same(a: Key, b: Key): bool { return a.equals(b); }
fn code(a: Key): usize { return a.hash(); }

// Force a probe chain across bucket zero, including after growth.
fn collision(key: i32): usize { return 31; }
fn by_tens(a: i32, b: i32): i32 { return compare_i32(a / 10, b / 10); }

fn main(): i32 {
    var labels = Map<Key, i32>.new(code, same);
    labels.insert(Key.new(3), 9);
    assert(labels.contains(Key.new(3)));
    assert(Key.new(3).compare(Key.new(4)) < 0);

    var m = Map<i32, i32>.new(collision, equal_i32);
    assert(m.is_empty() && is_none(m.remove(0)));
    var i = 0;
    while i < 20 {
        assert(is_none(m.insert(i, i + 1)));
        i += 1;
    }
    assert(unwrap_or(m.insert(4, 99), 0) == 5 && m.len() == 20);
    let keys = m.keys();
    let values = m.values();
    assert(unwrap_or(m.remove(3), 0) == 4 && !m.contains(3));
    assert(unwrap_or(m.get(4), 0) == 99);
    assert(unwrap_or(m.get(19), 0) == 20);
    assert(is_none(m.get(20)) && is_none(m.remove(3)));
    let remaining_keys = m.keys();
    let remaining_values = m.values();
    assert(remaining_keys.at(3) == 4 && remaining_values.at(3) == 99);
    assert(keys.at(3) == 3 && values.at(3) == 4);
    assert(compare_str("alphabet", "alpha") > 0);
    assert(hash_str("alpha") != hash_str("beta"));

    var words = Map<str, i32>.new(hash_str, equal_str);
    words.insert("language", 1);
    words.insert("cl" + "ust", 2);
    assert(unwrap_or(words.get("clust"), 0) == 2);
    assert(unwrap_or(words.remove("language"), 0) == 1);
    let word_keys = words.keys();
    assert(word_keys.at(0) == "clust");

    var a = Set<i32>.new(hash_i32, equal_i32);
    var b = Set<i32>.new(hash_i32, equal_i32);
    assert(a.insert(-1) && !a.insert(-1));
    a.insert(2);
    b.insert(2);
    b.insert(4);
    let both = a.intersection(b);
    let all = a.union(b);
    assert(a.remove(2) && !a.remove(2));
    assert(both.len() == 1 && both.contains(2));
    assert(all.len() == 3 && all.contains(-1) && all.contains(4));

    var items: Array<i32> = [21, 12, 23, 11, 10];
    sort_by<i32>(items, by_tens);
    assert(items[0] == 12 && items[1] == 11 && items[2] == 10);
    assert(items[3] == 21 && items[4] == 23);
    assert(unwrap_or(binary_search_by<i32>(items, 20, by_tens), 9) == 3);
    items.push(12);
    sort(items);
    assert(items[0] == 10 && items[5] == 23);
    assert(unwrap_or(binary_search(items, 12), 9) == 2);
    assert(is_none(binary_search(items, 13)));
    items.clear();
    sort(items);
    assert(is_none(binary_search(items, 0)));
    return 0;
}
