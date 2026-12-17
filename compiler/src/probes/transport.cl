// Scalar C calls are confined to byte transport.
extern "C" fn getchar(): i32;
extern "C" fn putchar(value: i32): i32;
extern "C" fn write(fd: i32, bytes: Array<u8>): i64;

pub fn read_input(): Array<u8> {
    var input: Array<u8> = [];
    while true {
        var next: i32 = 0;
        unsafe* { next = getchar(); }
        if next < 0 { break; }
        input.push(next as u8);
    }
    return input;
}

pub fn byte(value: u8) {
    var status: i32 = 0;
    unsafe* { status = putchar(value as i32); }
    assert(status >= 0);
}

pub fn number(value: usize) {
    var index: usize = 0;
    while index < 8 {
        byte(((value >> (index * 8)) & 255) as u8);
        index += 1;
    }
}

pub fn bytes(value: Array<u8>) {
    var index: usize = 0;
    while index < value.len() {
        byte(value[index]);
        index += 1;
    }
}

pub fn record(tag: u8, length: usize) {
    byte(tag);
    number(length);
}

pub fn invalid_input(): i32 {
    let message: string = "invalid PC01 input\n";
    var buffer: Array<u8> = [];
    var index: usize = 0;
    while index < message.len() {
        buffer.push(message[index]);
        index += 1;
    }
    var written: i64 = 0;
    unsafe* { written = write(2, buffer); }
    assert(written == buffer.len() as i64);
    return 2;
}
