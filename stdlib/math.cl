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

pub const I32_MIN: i32 = -2147483648;
pub const I32_MAX: i32 = 2147483647;
pub const U32_MAX: u32 = 4294967295;
pub const I64_MIN: i64 = -9223372036854775808;
pub const I64_MAX: i64 = 9223372036854775807;
pub const U64_MAX: u64 = 18446744073709551615;

// Signed overflow follows the caller's arithmetic mode.
pub fn abs(value: i32): i32 {
    return if value < 0 { -value } else { value };
}

pub fn pow(base: i32, exponent: u32): i32 {
    var product = 1;
    var factor = base;
    var n = exponent;
    while n != 0 {
        if (n & 1) != 0 { product = product * factor; }
        n = n >> 1;
        if n != 0 { factor = factor * factor; }
    }
    return product;
}

mod libm {
    #[link("m")]
    pub extern "C" {
        fn sqrt(x: f64): f64;
        fn round(x: f64): f64;
        fn floor(x: f64): f64;
        fn ceil(x: f64): f64;
    }
}

// These libm functions accept every f64 bit pattern and retain no data.
pub fn sqrt(value: f64): f64 { unsafe* { return libm.sqrt(value); } }
pub fn round(value: f64): f64 { unsafe* { return libm.round(value); } }
pub fn floor(value: f64): f64 { unsafe* { return libm.floor(value); } }
pub fn ceil(value: f64): f64 { unsafe* { return libm.ceil(value); } }
