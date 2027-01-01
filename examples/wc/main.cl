use core.string.String;
use core.result.Result;
use core.strconv.format_u64;

fn fail(code: i32): i32 {
    var text = String.new("wc: ");
    text.append(core.io.message(code));
    core.log.error(text);
    return 1;
}

fn count(input: core.io.Reader): i32 {
    var data = core.io.buffer(8192);
    var lines: u64 = 0;
    var words: u64 = 0;
    var bytes: u64 = 0;
    var in_word = false;
    while true {
        let n = match input.read(data) {
            Result.Ok(size) => size,
            Result.Err(err) => { return fail(err); },
        };
        if n == 0 { break; }
        bytes += n as u64;
        var i: usize = 0;
        while i < n {
            let b = data.at(i);
            if b == 10 { lines += 1; }
            let space = b == 32 || (b >= 9 && b <= 13);
            if !space && !in_word { words += 1; }
            in_word = !space;
            i += 1;
        }
    }
    var report = String.new(format_u64(lines));
    report.append(" ");
    report.append(format_u64(words));
    report.append(" ");
    report.append(format_u64(bytes));
    report.append("\n");
    return match core.io.stdout().write_text(report) {
        Result.Ok(_) => 0,
        Result.Err(err) => fail(err),
    };
}

fn main(): i32 {
    let args = match core.env.args() {
        Result.Ok(items) => items,
        Result.Err(err) => { return fail(err); },
    };
    if args.len() > 2 {
        core.log.error(String.new("usage: wc [file]"));
        return 2;
    }
    if args.len() < 2 || args.at(1).equals(String.new("-")) { return count(core.io.stdin()); }
    return match core.io.open_reader(args.at(1)) {
        Result.Ok(input) => count(input),
        Result.Err(err) => fail(err),
    };
}
