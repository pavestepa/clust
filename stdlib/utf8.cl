use core.string.String;
use core.result.Result;

pub const INVALID_UTF8: i32 = -9;

pub fn encode(text: String): Array<u8> {
    var bytes: Array<u8> = [];
    bytes.reserve(text.len());
    var i: usize = 0;
    while i < text.len() {
        bytes.push(text.at(i));
        i += 1;
    }
    return bytes;
}

// An empty array signals an embedded NUL. Empty text encodes to [0].
pub fn terminated(text: String): Array<u8> {
    var bytes = encode(text);
    if core.bytes.scan_byte(bytes, 0, 0) < bytes.len() { bytes.clear(); }
    else { bytes.push(0); }
    return bytes;
}

pub fn decode(bytes: Array<u8>): Result<String, i32> {
    return decode_range(bytes, 0, bytes.len());
}

// Decode exactly [start, end). Reject overlong forms, truncated sequences,
// surrogate code points and values outside the Unicode scalar range.
pub fn decode_range(bytes: Array<u8>, start: usize, end: usize): Result<String, i32> {
    if start > end || end > bytes.len() { return Result.Err(-1); }
    var out = String.new("");
    var i = start;
    while i < end {
        let first = bytes.at(i);
        i += 1;
        var code = first as u32;
        var extra: usize = 0;
        var minimum: u32 = 0;
        if first >= 128 {
            if first < 194 || first > 244 { return Result.Err(INVALID_UTF8); }
            if first < 224 { extra = 1; code -= 192; minimum = 128; }
            else if first < 240 { extra = 2; code -= 224; minimum = 2048; }
            else { extra = 3; code -= 240; minimum = 65536; }
        }
        if extra > end - i { return Result.Err(INVALID_UTF8); }
        while extra > 0 {
            let b = bytes.at(i);
            if b < 128 || b >= 192 { return Result.Err(INVALID_UTF8); }
            code = code * 64 + ((b - 128) as u32);
            i += 1;
            extra -= 1;
        }
        if code < minimum || code > 1114111 || (code >= 55296 && code <= 57343) {
            return Result.Err(INVALID_UTF8);
        }
        out.push(unicode_scalar_or_replacement(code));
    }
    return Result.Ok(out);
}
