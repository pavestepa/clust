use core.error.Failure;
use core.result.Result;

// Decimal only. Reject whitespace, embedded signs and non-ASCII digits.
// Check before multiplication, including when arithmetic checks are disabled.
fn magnitude(text: str, start: usize, limit: u64): Result<u64, Failure> {
    if start == text.len() { return Result.Err(Failure.new(1, "expected decimal digits")); }
    var n: u64 = 0;
    var i = start;
    while i < text.len() {
        let c = text.at(i);
        if c < 48 || c > 57 { return Result.Err(Failure.new(2, "invalid decimal digit")); }
        let digit = (c - 48) as u64;
        if n > (limit - digit) / 10 {
            return Result.Err(Failure.new(3, "integer out of range"));
        }
        n = n * 10 + digit;
        i += 1;
    }
    return Result.Ok(n);
}

pub fn parse_u64(text: str): Result<u64, Failure> {
    let start: usize = if text.starts_with("+") { 1 } else { 0 };
    return magnitude(text, start, 18446744073709551615);
}

fn signed(text: str, maximum: u64): Result<i64, Failure> {
    let negative = text.starts_with("-");
    let start: usize = if negative || text.starts_with("+") { 1 } else { 0 };
    let limit = if negative { maximum + 1 } else { maximum };
    return match magnitude(text, start, limit) {
        Result.Err(error) => Result.Err(error),
        Result.Ok(n) => {
            var value: i64 = 0;
            if negative && n != 0 { value = -((n - 1) as i64) - 1; }
            else { value = n as i64; }
            Result<i64, Failure>.Ok(value)
        },
    };
}

pub fn parse_i64(text: str): Result<i64, Failure> {
    return signed(text, 9223372036854775807);
}

pub fn parse_i32(text: str): Result<i32, Failure> {
    return match signed(text, 2147483647) {
        Result.Ok(n) => Result.Ok(n as i32),
        Result.Err(error) => Result.Err(error),
    };
}

pub fn parse_u32(text: str): Result<u32, Failure> {
    let start: usize = if text.starts_with("+") { 1 } else { 0 };
    return match magnitude(text, start, 4294967295) {
        Result.Ok(n) => Result.Ok(n as u32),
        Result.Err(error) => Result.Err(error),
    };
}

pub fn format_u64(value: u64): str {
    let digits = "0123456789";
    var result = "";
    var n = value;
    while true {
        let i = (n % 10) as usize;
        result = digits.slice(i, i + 1) + result;
        n = n / 10;
        if n == 0 { break; }
    }
    return result;
}

pub fn format_i64(value: i64): str {
    if value < 0 { return "-" + format_u64((-(value + 1) as u64) + 1); }
    return format_u64(value as u64);
}

pub fn format_i32(value: i32): str { return format_i64(value as i64); }
pub fn format_u32(value: u32): str { return format_u64(value as u64); }
