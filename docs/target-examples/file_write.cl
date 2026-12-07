use core.fs.{open, create};
use core.result.Result;

fn main(): async i32 {
    let source = match open("sample.txt") {
        Result.Ok(file) => file,
        Result.Err(_) => { return 1; },
    };
    let output = match create("output.txt") {
        Result.Ok(file) => file,
        Result.Err(_) => { return 2; },
    };
    return match source.read_at(0) {
        Result.Ok(chunk) => match output.write_all_at(0, chunk.1, chunk.0) {
            Result.Ok(_) => 0,
            Result.Err(_) => 5,
        },
        Result.Err(_) => 3,
    };
}
