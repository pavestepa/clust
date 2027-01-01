use core.result.Result;
use core.io.buffer;

pub const UNAVAILABLE: i32 = -32;
pub const PROVIDER_ERROR: i32 = -34;
pub const AUTH_FAILED: i32 = -35;

extern "C" {
    fn clust_std_crypto_v1(op: i32, key: Array<u8>, data: Array<u8>, var out: Array<u8>): i32;
    fn clust_std_aead_v1(seal: i32, key: Array<u8>, data: Array<u8>, aad: Array<u8>, var out: Array<u8>): i32;
}

fn compute(op: i32, key: Array<u8>, data: Array<u8>, size: usize): Result<Array<u8>, i32> {
    if size > 2147483647 { return Result.Err(-7); }
    var out = buffer(size);
    unsafe* {
        let rc = clust_std_crypto_v1(op, key, data, out);
        if rc != 0 { return Result.Err(rc); }
    }
    return Result.Ok(out);
}

pub fn random_bytes(count: usize): Result<Array<u8>, i32> {
    let empty: Array<u8> = [];
    return compute(0, empty, empty, count);
}

pub fn equal(left: Array<u8>, right: Array<u8>): Result<bool, i32> {
    var out: Array<u8> = [];
    unsafe* {
        let rc = clust_std_crypto_v1(1, left, right, out);
        if rc < 0 { return Result.Err(rc); }
        return Result.Ok(rc == 1);
    }
}

pub fn sha256(data: Array<u8>): Result<Array<u8>, i32> {
    let empty: Array<u8> = [];
    return compute(2, empty, data, 32);
}

pub fn sha512(data: Array<u8>): Result<Array<u8>, i32> {
    let empty: Array<u8> = [];
    return compute(3, empty, data, 64);
}

pub fn hmac_sha256(key: Array<u8>, data: Array<u8>): Result<Array<u8>, i32> {
    return compute(4, key, data, 32);
}

fn cipher(encrypt: bool, key: Array<u8>, data: Array<u8>, aad: Array<u8>): Result<Array<u8>, i32> {
    if key.len() != 32 || (!encrypt && data.len() < 28) { return Result.Err(-1); }
    if data.len() > 2147483647 || aad.len() > 2147483647 { return Result.Err(-7); }
    let size = if encrypt { data.len() + 28 } else { data.len() - 28 };
    var out = buffer(size);
    unsafe* {
        let rc = clust_std_aead_v1(if encrypt { 1 } else { 0 }, key, data, aad, out);
        if rc != 0 { return Result.Err(rc); }
    }
    return Result.Ok(out);
}

pub fn seal(key: Array<u8>, plaintext: Array<u8>, aad: Array<u8>): Result<Array<u8>, i32> {
    return cipher(true, key, plaintext, aad);
}

pub fn open(key: Array<u8>, packet: Array<u8>, aad: Array<u8>): Result<Array<u8>, i32> {
    return cipher(false, key, packet, aad);
}
