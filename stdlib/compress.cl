use core.result.Result;
use core.bytes.append_range;

pub const GZIP: i32 = 31;
pub const ZLIB: i32 = 15;
pub const DEFLATE: i32 = -15;
pub const CORRUPT: i32 = -33;
pub const TOO_LARGE: i32 = -7;

extern "C" fn clust_std_codec_v1(format: i32, level: i32, input: Array<u8>, var out: Array<u8>): i64;

fn transform(input: Array<u8>, format: i32, level: i32, limit: usize): Result<Array<u8>, i32> {
    if input.len() > 4294967295 { return Result.Err(TOO_LARGE); }
    // Reserve a sentinel byte to distinguish exact fits from overflow.
    let ceiling: usize = if limit >= 4294967295 { 4294967295 } else { limit + 1 };
    var size: usize = if ceiling < 4096 { ceiling } else { 4096 };
    var data: Array<u8> = [];
    while true {
        var buffer = core.io.buffer(size);
        var rc: i64 = 0;
        unsafe* { rc = clust_std_codec_v1(format, level, input, buffer); }
        if rc >= 0 {
            if (rc as usize) > limit { return Result.Err(TOO_LARGE); }
            append_range(data, buffer, 0, rc as usize);
            break;
        }
        if rc != -7 || size == ceiling { return Result.Err(rc as i32); }
        size = if size > ceiling / 2 { ceiling } else { size * 2 };
    }
    return Result.Ok(data);
}

pub fn encode(input: Array<u8>, format: i32, level: i32): Result<Array<u8>, i32> {
    if level < -1 || level > 9 { return Result.Err(-1); }
    return transform(input, format, level, 4294967295);
}

pub fn decode(input: Array<u8>, format: i32, limit: usize): Result<Array<u8>, i32> {
    return transform(input, format, -2, limit);
}

pub fn gzip(input: Array<u8>): Result<Array<u8>, i32> { return encode(input, GZIP, -1); }
pub fn gunzip(input: Array<u8>, limit: usize): Result<Array<u8>, i32> { return decode(input, GZIP, limit); }
