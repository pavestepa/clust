use core.string.String;
use crate.source.valid_utf8;
use crate.diagnostic.append_name;
use crate.loader.bytes;

extern "C" {
    fn frontend_argc(): i32;
    fn frontend_arg(index: i32, var data: Array<u8>): i64;
    fn frontend_regular(path: Array<u8>): i32;
    fn frontend_realpath(path: Array<u8>, var data: Array<u8>): i64;
    fn frontend_read(path: Array<u8>, var data: Array<u8>): i64;
    fn frontend_error(var data: Array<u8>): i64;
}

pub fn argc(): i32 {
    unsafe* { return frontend_argc(); }
}

fn buffer(size: usize): Array<u8> {
    var data: Array<u8> = [];
    data.reserve(size);
    while data.len() < size { data.push(0); }
    return data;
}

fn text(var data: Array<u8>, n: i64): String {
    if n < 0 || n as usize > data.len() { return String.new(""); }
    while data.len() > n as usize { data.pop(); }
    var name = String.new("");
    if valid_utf8(data) { append_name(name,data); }
    return name;
}

pub fn arg(index: i32): String {
    var data = buffer(4096);
    var n: i64 = 0;
    unsafe* { n = frontend_arg(index,data); }
    if n > data.len() as i64 {
        data = buffer(n as usize);
        unsafe* { n = frontend_arg(index,data); }
    }
    return text(data,n);
}

pub fn regular(path: String): bool {
    let name = bytes(path);
    unsafe* { return frontend_regular(name) != 0; }
}

pub fn error(): String {
    var data = buffer(1024);
    var n: i64 = 0;
    unsafe* { n = frontend_error(data); }
    return text(data,n);
}

pub fn canonical(path: String, var errors: Array<String>): String {
    let name = bytes(path);
    var data = buffer(4096);
    var n: i64 = 0;
    unsafe* { n = frontend_realpath(name,data); }
    if n > data.len() as i64 {
        data = buffer(n as usize);
        unsafe* { n = frontend_realpath(name,data); }
    }
    if n < 0 { errors.push(error()); }
    let result = text(data,n);
    if n >= 0 && result.len() == 0 { errors.push(String.new("invalid source path")); }
    return result;
}

pub fn read_file(path: String, var errors: Array<String>): Array<u8> {
    let name = bytes(path);
    var data = buffer(4096);
    var n: i64 = 0;
    while true {
        unsafe* { n = frontend_read(name,data); }
        if n <= data.len() as i64 { break; }
        let size = data.len()*2;
        data = buffer(size);
    }
    if n < 0 { errors.push(error()); }
    else {
        while data.len() > n as usize { data.pop(); }
        if !valid_utf8(data) { errors.push(String.new("stream did not contain valid UTF-8")); }
    }
    return data;
}
