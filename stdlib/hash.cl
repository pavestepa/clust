// Equal keys must have equal, stable hashes. These deterministic hashes
// are intended for in-memory collections with trusted input.
pub interface Hash {
    fn hash(self): usize;
}

pub fn hash_usize(value: usize): usize {
    let folded = value ^ (value >> 32);
    return folded ^ (folded >> 16);
}

pub fn hash_i32(value: i32): usize {
    return hash_usize((value as i64 + 2147483648) as usize);
}

pub fn hash_str(value: str): usize {
    var result: usize = 0;
    var i: usize = 0;
    while i < value.len() {
        result = ((result * 16777619) ^ (value.at(i) as usize)) & 4294967295;
        i += 1;
    }
    return result;
}
