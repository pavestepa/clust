use core.result.{Result, is_err, unwrap_or};
use core.string.String;
use core.utf8.encode;
use core.crypto.{random_bytes, sha256, sha512, hmac_sha256, seal, open, equal};

fn bytes(result: Result<Array<u8>, i32>): Array<u8> {
    return match result {
        Result.Ok(value) => value.clone(),
        Result.Err(_) => { assert(false); return core.io.buffer(0); },
    };
}

fn main(): i32 {
    let key = match random_bytes(32) {
        Result.Ok(data) => data,
        Result.Err(e) => { if e == core.crypto.UNAVAILABLE { return 77; } return 1; },
    };
    assert(key.len() == 32);
    let digest: Array<u8> = [186,120,22,191,143,1,207,234,65,65,64,222,93,174,34,35,
        176,3,97,163,150,23,122,156,180,16,255,97,242,0,21,173];
    let input = encode(String.new("abc"));
    assert(unwrap_or(equal(bytes(sha256(input)), digest), false));
    assert(bytes(sha512(input)).len() == 64);
    let mac: Array<u8> = [51,38,119,74,11,41,96,70,85,51,204,189,234,19,107,152,
        121,19,10,202,141,82,213,131,241,183,224,79,186,42,53,101];
    let text = encode(String.new("Clust"));
    let auth = bytes(hmac_sha256(encode(String.new("key")), text));
    assert(unwrap_or(equal(auth, mac), false));
    assert(!unwrap_or(equal(auth, digest), true));
    let aad = encode(String.new("report"));
    // Interoperability fixture generated with Python cryptography's AESGCM.
    let known: Array<u8> = [0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,
        16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31];
    let packet: Array<u8> = [0,1,2,3,4,5,6,7,8,9,10,11,4,110,163,104,177,
        99,102,75,144,238,65,74,239,128,198,106,116,251,186,243,81];
    assert(unwrap_or(equal(bytes(open(known, packet, aad)), text), false));
    let wire = bytes(seal(key, text, aad));
    assert(wire.len() == text.len() + 28);
    assert(unwrap_or(equal(bytes(open(key, wire, aad)), text), false));
    assert(is_err(open(key, wire, input)));
    assert(is_err(seal(input, text, aad)));
    var damaged = wire.clone();
    damaged[12] = if wire.at(12) == 0 { 1 } else { 0 };
    match open(key, damaged, aad) {
        Result.Ok(_) => { assert(false); },
        Result.Err(code) => { assert(code == core.crypto.AUTH_FAILED); },
    };
    let empty: Array<u8> = [];
    let sealed = bytes(seal(key, empty, empty));
    assert(bytes(open(key, sealed, empty)).len() == 0);
    assert(is_err(open(key, empty, empty)));
    return 0;
}
