// The scalar functions use checked arithmetic and ordinary comparisons.
pub fn min(left: i32, right: i32): i32 {
    return if left < right { left } else { right };
}

pub fn max(left: i32, right: i32): i32 {
    return if left > right { left } else { right };
}

pub fn clamp(value: i32, lower: i32, upper: i32): i32 {
    assert(lower <= upper);
    return min(max(value, lower), upper);
}
