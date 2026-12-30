use core.fs.{open, create};
use core.result.Result;

fn main(): async i32 {
    let source = match open("sample.txt") {
        Result.Ok(file) => file, Result.Err(_) => { return 1; },
    };
    let target = match create("ranges.txt") {
        Result.Ok(file) => file, Result.Err(_) => { return 2; },
    };
    let data = match source.read_at(0) {
        Result.Ok(chunk) => chunk.1, Result.Err(_) => { return 3; },
    };
    assert(match target.write_range_at(1, data, 2, 2) { Result.Ok(n) => n == 2, Result.Err(_) => false });
    assert(match target.write_range_at(0, data, 4095, 2) { Result.Ok(_) => false, Result.Err(_) => true });
    assert(match target.write_all_at(3, data, 5) { Result.Ok(_) => true, Result.Err(_) => false });
    assert(match source.read_at(6) { Result.Ok(chunk) => chunk.0 == 0 && chunk.1[0] == 0, Result.Err(_) => false });
    return 0;
}
