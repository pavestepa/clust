use core.result.Result;
use core.string.String;

extern "C" fn clust_std_run_v1(data: Array<u8>): i32;

// Search PATH, inherit standard streams and environment, and wait for exit.
// Arguments are separate strings. No quoting or shell expansion is applied.
pub fn run(program: String, arguments: Array<String>): Result<i32, i32> {
    var data = core.utf8.terminated(program);
    if data.len() < 2 { return Result.Err(-1); }
    var i: usize = 0;
    while i < arguments.len() {
        let item = core.utf8.terminated(arguments.at(i));
        if item.len() == 0 { return Result.Err(-1); }
        core.bytes.append_range(data, item, 0, item.len());
        i += 1;
    }
    unsafe* {
        let code = clust_std_run_v1(data);
        if code < 0 { return Result.Err(code); }
        return Result.Ok(code);
    }
}
