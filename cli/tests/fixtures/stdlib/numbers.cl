use core.strconv.{parse_u64, parse_i64, parse_i32, parse_u32, format_i64, format_u64, format_i32, format_u32};
use core.math.{I32_MIN, I32_MAX, U32_MAX, I64_MIN, I64_MAX, U64_MAX, abs, pow, sqrt, round, floor, ceil};
use core.error.describe;
use core.result.{Result, unwrap_or, is_err};

fn main(): i32 {
    assert(I32_MIN == -I32_MAX - 1 && I64_MIN == -I64_MAX - 1);
    assert(abs(-4) == 4 && pow(-2, 3) == -8 && pow(0, 0) == 1);
    assert(pow(I32_MAX, 1) == I32_MAX);
    assert(sqrt(4.0) == 2.0);
    assert(round(-2.5) == -3.0 && floor(1.7) == 1.0 && ceil(-1.7) == -1.0);
    assert(format_i32(I32_MIN) == "-2147483648");
    assert(format_i64(I64_MIN) == "-9223372036854775808");
    assert(format_u32(U32_MAX) == "4294967295");
    assert(format_u64(U64_MAX) == "18446744073709551615");
    assert(format_u64(0) == "0");
    assert(unwrap_or(parse_i32("-2147483648"), 0) == I32_MIN);
    assert(unwrap_or(parse_i64(format_i64(I64_MIN)), 0) == I64_MIN);
    assert(unwrap_or(parse_i64("+9223372036854775807"), 0) == I64_MAX);
    assert(unwrap_or(parse_u64("+18446744073709551615"), 0) == U64_MAX);
    assert(unwrap_or(parse_u32("0004294967295"), 0) == U32_MAX);
    assert(is_err(parse_i64("-9223372036854775809")));
    assert(is_err(parse_u64("18446744073709551616")));
    assert(is_err(parse_u32("4294967296")) && is_err(parse_u32("-1")));
    assert(is_err(parse_i32("-")) && is_err(parse_i32("")));
    assert(is_err(parse_i32(" 3")) && is_err(parse_i32("1x")));
    match parse_i32("2147483648") {
        Result.Ok(_) => { assert(false); },
        Result.Err(e) => { assert(e.code() == 3 && describe(e) == "integer out of range"); },
    };
    return 0;
}
