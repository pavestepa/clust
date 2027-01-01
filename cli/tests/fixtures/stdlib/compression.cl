use core.result.{Result, is_err};
use core.compress.{GZIP, ZLIB, DEFLATE, encode, decode, gunzip};

fn data(result: Result<Array<u8>, i32>): Array<u8> {
    return match result {
        Result.Ok(bytes) => bytes.clone(),
        Result.Err(_) => { assert(false); return core.io.buffer(0); },
    };
}

fn check(format: i32, reference: Array<u8>) {
    let source = data(decode(reference, format, 6));
    assert(source.len() == 6 && source.at(0) == 67 && source.at(4) == 116 && source.at(5) == 0);
    assert(is_err(decode(reference, format, 5)));
    var large = core.io.buffer(32769);
    large[32768] = 123;
    let compressed = data(encode(large, format, 6));
    let out = data(decode(compressed, format, large.len()));
    assert(out.len() == large.len() && out.at(32768) == 123 && out.at(0) == 0);
    assert(is_err(decode(compressed, format, 1024)));
    let stored = data(encode(large, format, 0));
    assert(stored.len() > large.len());
    let empty: Array<u8> = [];
    let packed = data(encode(empty, format, -1));
    assert(data(decode(packed, format, 0)).len() == 0);
    assert(is_err(decode(empty, format, 6)));
    var cut = compressed.clone();
    cut.pop();
    assert(is_err(decode(cut, format, 65536)));
    var trailing = compressed.clone();
    trailing.push(1);
    assert(is_err(decode(trailing, format, 65536)));
}

fn main(): i32 {
    // All three reference streams were produced by Python's zlib module.
    let gzip: Array<u8> = [31,139,8,0,0,0,0,0,0,19,115,206,41,45,46,97,0,0,120,121,201,37,6,0,0,0];
    let zlib: Array<u8> = [120,156,115,206,41,45,46,97,0,0,7,201,2,12];
    let raw: Array<u8> = [115,206,41,45,46,97,0,0];
    check(GZIP, gzip);
    check(ZLIB, zlib);
    check(DEFLATE, raw);
    var file = gzip.clone();
    core.bytes.append_range(file, gzip, 0, gzip.len());
    assert(data(gunzip(file, 12)).len() == 12);
    assert(is_err(gunzip(file, 11)));
    file[18] = 0;
    assert(is_err(gunzip(file, 12)));
    assert(is_err(encode(gzip, GZIP, 10)));
    assert(is_err(decode(gzip, ZLIB, 100)));
    return 0;
}
