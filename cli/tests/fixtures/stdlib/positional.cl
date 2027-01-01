use core.fs.{open, write_text};
use core.result.{Result, is_ok};
use core.string.String;

// Exercise the source fallback for positional I/O with the synchronous
// byte-array ABI and the actual OS arguments in the same executable.
fn main(): async i32 {
    let args = match core.env.args() {
        Result.Ok(values) => values,
        Result.Err(_) => { return 1; },
    };
    assert(args.len() == 2);
    assert(is_ok(write_text(String.new("sample.txt"), args.at(1))));
    return match open("sample.txt") {
        Result.Ok(file) => match file.read_at(0) {
            Result.Ok(chunk) => if chunk.0 == 6 && chunk.1[0] == 67 { 0 } else { 1 },
            Result.Err(_) => 2,
        },
        Result.Err(_) => 3,
    };
}
