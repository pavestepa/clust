use core.result.Result;
use core.string.String;

extern "C" {
    fn clust_std_argc_v1(): i32;
    fn clust_std_arg_v1(index: i32, var out: Array<u8>): i64;
    fn clust_std_env_v1(name: Array<u8>, var out: Array<u8>): i64;
    fn clust_std_cwd_v1(var out: Array<u8>): i64;
}

fn read_text(index: i32, name: Array<u8>): Result<String, i32> {
    var buf: Array<u8> = [];
    while true {
        var count: i64 = 0;
        unsafe* {
            if index >= 0 { count = clust_std_arg_v1(index, buf); }
            else if index == -1 { count = clust_std_env_v1(name, buf); }
            else { count = clust_std_cwd_v1(buf); }
        }
        if count < 0 { return Result.Err(count as i32); }
        let length = count as usize;
        if length <= buf.len() { return core.utf8.decode_range(buf, 0, length); }
        let more = length - buf.len();
        buf.reserve(length);
        core.bytes.append_zeros(buf, more);
    }
    return Result.Err(-8);
}

// Includes the executable name at position zero.
pub fn args(): Result<Array<String>, i32> {
    var out: Array<String> = [];
    var count: i32 = 0;
    unsafe* { count = clust_std_argc_v1(); }
    let empty: Array<u8> = [];
    var i: i32 = 0;
    while i < count {
        match read_text(i, empty) {
            Result.Ok(text) => { out.push(text); },
            Result.Err(error) => { return Result.Err(error); },
        };
        i += 1;
    }
    return Result.Ok(out);
}

// An unset variable returns MISSING. A present, empty value is successful.
pub fn get(name: String): Result<String, i32> {
    return read_text(-1, core.utf8.terminated(name));
}

pub fn current_dir(): Result<String, i32> {
    let empty: Array<u8> = [];
    return read_text(-2, empty);
}
