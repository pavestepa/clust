use core.fs.open;
use core.result.Result;

fn main(): async i32 {
    return match open("sample.txt") {
        Result.Ok(file) => match file.read_at(0) {
            Result.Ok(chunk) => if chunk.0 == 6 && chunk.1[0] == 67 { 0 } else { 1 },
            Result.Err(_) => 2,
        },
        Result.Err(_) => 3,
    };
}
