// Equality is an equivalence relation. A total comparator returns a negative
// number, zero or a positive number for less, equal or greater respectively.
pub interface Eq<T> {
    fn equals(self, other: T): bool;
}

pub interface Ord<T> {
    fn compare(self, other: T): i32;
}

pub fn equal_i32(a: i32, b: i32): bool { return a == b; }
pub fn equal_usize(a: usize, b: usize): bool { return a == b; }
pub fn equal_str(a: str, b: str): bool { return a == b; }

pub fn compare_i32(a: i32, b: i32): i32 {
    if a < b { return -1; }
    if a > b { return 1; }
    return 0;
}

pub fn compare_usize(a: usize, b: usize): i32 {
    if a < b { return -1; }
    if a > b { return 1; }
    return 0;
}

pub fn compare_str(a: str, b: str): i32 {
    var i: usize = 0;
    while i < a.len() && i < b.len() {
        let order = compare_i32(a.at(i) as i32, b.at(i) as i32);
        if order != 0 { return order; }
        i += 1;
    }
    return compare_usize(a.len(), b.len());
}
