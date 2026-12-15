use core.bytes.{appendRange, appendZeros};
extern "C" fn getchar(): i32;
extern "C" fn snapshot(): i32;

// The probe records requested live bytes at each snapshot. An extra use
// after suspension must pin the original allocation through the second mark.
fn main(): async i32 {
    var control: i32 = 0;
    unsafe* { control = getchar(); }
    let bytes: usize = if control % 3 == 0 { 4096 } else { if control % 3 == 1 { 1048576 } else { 16777216 } };
    let length: usize = if control % 2 == 0 { 20 } else { 1024 };
    var original: Array<u8> = [];
    original.reserve(bytes);
    appendZeros(original, bytes);
    original.set(97, 77);
    var field: Array<u8> = [];
    appendRange(field, original, 97, length);
    unsafe* { snapshot(); }
    if control >= 6 { sleepMillis(1); } else { yieldNow(); }
    unsafe* { snapshot(); }
    assert(field.len() == length && field.at(0) == 77);
    // SECOND_USE
    return 0;
}
